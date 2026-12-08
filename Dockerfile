# syntax=docker/dockerfile:1.7
#
# math-lab: SageMath in JupyterLab for number theory and cryptography.
#
#   * SageMath (conda-forge) + JupyterLab; Sage is the default kernel
#   * PARI/GP kernel (xeus-gp)
#   * jupyterlab-git + nbdime: stage, commit, diff, push and pull from the sidebar
#   * Lattices: fpylll (ships with Sage), G6K, flatter, lattice-estimator
#   * Factoring and finite-field discrete logs: CADO-NFS
#   * Groebner bases: msolve (Sage detects it automatically)
#   * Real primitives and CTF plumbing: PyCryptodome, pwntools
#
# Everything you care about lives under /data (bind-mounted by docker-compose.yaml):
#   /data/          your notebooks / git repo; Jupyter's file-browser root
#   /data/.state/   container dotfiles: HOME, ~/.sage, Jupyter settings and
#                   workspaces, %pip installs, the login token. It holds a
#                   .gitignore of "*", so git never sees it.
#
# Upstream refs are build args. To refresh everything:
#   docker compose build --pull --no-cache && docker compose up -d
# G6K is compiled with -march=native: build the image on the machine that runs it.

ARG BASE_IMAGE=mambaorg/micromamba:latest
FROM ${BASE_IMAGE}

ARG SAGE_VERSION=10.10
ARG MSOLVE_REF=v0.11.0
ARG FLATTER_REF=main
ARG G6K_REF=master
ARG ESTIMATOR_REF=main
ARG CADO_REPO=https://gitlab.inria.fr/cado-nfs/cado-nfs.git
ARG CADO_REF=master

# --- Conda environment -------------------------------------------------------
# The compiler toolchain stays in the image on purpose: %pip packages with C
# extensions build against the same libraries Sage uses. flatter needs Eigen 3.x.
RUN micromamba install --yes --name base \
        --channel conda-forge --override-channels --channel-priority strict \
        "sage=${SAGE_VERSION}" jupyterlab jupyterlab-git \
        pycryptodome pwntools requests flask \
        c-compiler cxx-compiler make cmake autoconf automake libtool pkg-config \
        "eigen=3.4" cython pip git perl \
    && micromamba clean --all --yes

# Run the remaining RUN steps inside the activated env (compilers, CONDA_PREFIX).
ARG MAMBA_DOCKERFILE_ACTIVATE=1

# --- msolve: Groebner bases / polynomial system solving ----------------------
RUN set -eux; \
    git clone --depth 1 --branch "${MSOLVE_REF}" https://github.com/algebraic-solving/msolve /tmp/msolve; \
    cd /tmp/msolve; \
    ./autogen.sh; \
    ./configure --prefix="${MAMBA_ROOT_PREFIX}"; \
    make -j"$(nproc)"; \
    make install; \
    cd /; rm -rf /tmp/msolve; \
    msolve -V

# --- flatter: fast lattice reduction -----------------------------------------
RUN set -eux; \
    git clone --depth 1 --branch "${FLATTER_REF}" https://github.com/keeganryan/flatter /tmp/flatter; \
    cmake -S /tmp/flatter -B /tmp/flatter/build -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_INSTALL_PREFIX="${MAMBA_ROOT_PREFIX}" -DCMAKE_PREFIX_PATH="${MAMBA_ROOT_PREFIX}"; \
    cmake --build /tmp/flatter/build -j"$(nproc)"; \
    cmake --install /tmp/flatter/build; \
    rm -rf /tmp/flatter; \
    latticegen q 20 10 20 b > /tmp/b.txt; flatter -q /tmp/b.txt > /dev/null; rm /tmp/b.txt

# --- G6K: lattice sieving (built against Sage's fplll/fpylll) ----------------
RUN set -eux; \
    git clone --depth 1 --branch "${G6K_REF}" https://github.com/fplll/g6k /tmp/g6k; \
    cd /tmp/g6k; \
    pip install --no-build-isolation --no-deps --no-cache-dir .; \
    cd /; rm -rf /tmp/g6k; \
    python -c "import g6k"

# --- lattice-estimator: LWE/NTRU/SIS attack-cost estimates -------------------
RUN pip install --no-deps --no-cache-dir \
        "git+https://github.com/malb/lattice-estimator@${ESTIMATOR_REF}"

# --- CADO-NFS: number field sieve for factoring and discrete logs ------------
# (the slowest step: expect tens of minutes on a laptop)
# CADO links its own embedded, static gf2x, which has FFT routines the env's
# libgf2x lacks. Its build dir must come before the env's lib dir in the -L
# search order, or the linker picks the wrong libgf2x.
RUN set -eux; \
    git clone --depth 1 --branch "${CADO_REF}" "${CADO_REPO}" /tmp/cado; \
    export GMP="${MAMBA_ROOT_PREFIX}"; \
    export LDFLAGS="-L/tmp/cado/build/gf2x/.libs ${LDFLAGS}"; \
    cmake -S /tmp/cado -B /tmp/cado/build \
          -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="${MAMBA_ROOT_PREFIX}"; \
    cmake --build /tmp/cado/build -j"$(nproc)"; \
    cmake --install /tmp/cado/build; \
    rm -rf /tmp/cado; \
    cado-nfs.py --help > /dev/null

# --- PARI/GP Jupyter kernel (xeus-gp) ----------------------------------------
# conda-forge has no xeus-gp, so take the self-contained binary from the
# passagemath-pari wheel and register our own kernelspec for it.
RUN set -eux; \
    xg="${MAMBA_ROOT_PREFIX}/opt/xeus-gp"; \
    kdir="${MAMBA_ROOT_PREFIX}/share/jupyter/kernels/xeus-gp"; \
    pip install --no-deps --no-cache-dir --target "$xg" passagemath-pari; \
    mkdir -p "$kdir"; \
    cp "$xg"/share/jupyter/kernels/xeus-gp/logo-* "$kdir"/; \
    find "$xg" -mindepth 1 -maxdepth 1 ! -name sage_wheels ! -name passagemath_pari.libs -exec rm -rf {} +; \
    printf '{"display_name": "PARI/GP (xeus-gp)", "language": "gp", "argv": ["%s", "-f", "{connection_file}"]}\n' \
        "$xg/sage_wheels/bin/xeus-gp" > "$kdir/kernel.json"; \
    "$xg/sage_wheels/bin/xeus-gp" --version

# --- Jupyter + git defaults ---------------------------------------------------
# safe.directory: the bind mount's owner can differ from the container user.
RUN set -eux; \
    git config --system safe.directory '*'; \
    git config --system init.defaultBranch main; \
    printf '%s\n' \
      '{' \
      '  "ServerApp": {"root_dir": "/data", "ip": "0.0.0.0", "port": 8888, "open_browser": false},' \
      '  "MappingKernelManager": {"default_kernel_name": "sagemath"}' \
      '}' > "${MAMBA_ROOT_PREFIX}/etc/jupyter/jupyter_server_config.json"

COPY --chmod=0755 <<'EOF' /usr/local/bin/start-math-lab
#!/usr/bin/env bash
# Prepare persistent state under $DATA_DIR, then launch Sage's JupyterLab.
set -euo pipefail

state="${DATA_DIR}/.state"
mkdir -p "$HOME" "$JUPYTER_RUNTIME_DIR" "$XDG_CACHE_HOME"
# Create the user site-packages dir up front: Python only puts it on sys.path if it
# exists at startup, and %pip installs land there (the conda env is read-only).
mkdir -p "$(python -c 'import site; print(site.getusersitepackages())')"

# A .gitignore of "*" inside .state/ hides it from git without touching your repo's .gitignore.
[[ -e "$state/.gitignore" ]] || printf '*\n' > "$state/.gitignore"

# Stable login token: JUPYTER_TOKEN from the environment, or one generated once and kept in .state/.
if [[ -z "${JUPYTER_TOKEN:-}" ]]; then
  token_file="$state/jupyter-token"
  if [[ ! -s "$token_file" ]]; then
    (umask 077; python -c 'import secrets; print(secrets.token_urlsafe(24))' > "$token_file")
  fi
  JUPYTER_TOKEN="$(<"$token_file")"
  export JUPYTER_TOKEN
fi

echo "math-lab: open http://localhost:${LAB_PORT:-8888}/lab?token=${JUPYTER_TOKEN}"
# Same server `sage -n jupyterlab` starts, but this form passes extra --ServerApp.* flags through.
exec jupyter lab "$@"
EOF

# Container dotfiles live in the bind mount. The Jupyter runtime dir (sockets,
# connection files) and caches stay container-local.
ENV DATA_DIR=/data \
    HOME=/data/.state/home \
    PYTHONUSERBASE=/data/.state/home/.local \
    JUPYTER_RUNTIME_DIR=/tmp/jupyter-runtime \
    XDG_CACHE_HOME=/tmp/cache \
    USER=mathlab \
    PATH=/data/.state/home/.local/bin:${MAMBA_ROOT_PREFIX}/bin:${PATH}

WORKDIR /data
EXPOSE 8888
CMD ["start-math-lab"]
