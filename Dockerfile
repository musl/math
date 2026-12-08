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
#   * Lean 4 + Mathlib: %%lean cells in notebooks (%load_ext lean_magic), lean-mathlib for files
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
# On arm64, G6K uses its portable GCC-vector code. Two source fixes make that build:
#   - its two <immintrin.h> includes are x86-only; guard them
#   - aligned(16) on its vector typedefs crashes aarch64 GCC 14-16 (internal compiler
#     error in aarch64_function_arg_alignment); 16 bytes is already the default
#     alignment there, so dropping it changes no layout
# x86 builds are left untouched. The final check runs a real sieve, not just an import.
RUN set -eux; \
    git clone --depth 1 --branch "${G6K_REF}" https://github.com/fplll/g6k /tmp/g6k; \
    cd /tmp/g6k; \
    case "$(uname -m)" in \
      x86_64|i?86) ;; \
      *) sed -i 's@^#include <immintrin.h>@#if defined(__x86_64__) || defined(__i386__)\n#include <immintrin.h>\n#endif@' \
             kernel/simd.h kernel/bdgl_sieve.cpp; \
         sed -i 's@, aligned(16)))@))@' kernel/simd.h ;; \
    esac; \
    pip install --no-build-isolation --no-deps --no-cache-dir .; \
    cd /; rm -rf /tmp/g6k; \
    python -c "from fpylll import IntegerMatrix, LLL, FPLLL; from g6k import Siever; FPLLL.set_random_seed(1); A = LLL.reduction(IntegerMatrix.random(40, 'qary', k=20, bits=20)); g = Siever(A); g.initialize_local(0, 0, 40); g(alg='gauss'); assert len(g) > 0"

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

# --- Lean 4 + Mathlib ----------------------------------------------------------
# elan (Lean's toolchain manager) with one toolchain; a Lake project holding Mathlib
# and its prebuilt .olean cache (~5 GB); the Lean REPL behind the %%lean cell magic.
# LEAN_VERSION must be a tag that exists for Lean, Mathlib and the REPL alike.
# Declared here, not at the top, so changing it only rebuilds the Lean layers.
ARG LEAN_VERSION=v4.36.0
ENV ELAN_HOME=/opt/elan \
    PATH=/opt/elan/bin:${PATH}
USER root
RUN mkdir -p /opt/elan /opt/lean && chown "${MAMBA_USER}:${MAMBA_USER}" /opt/elan /opt/lean
USER $MAMBA_USER

# Toolchains dir is world-writable so a project pinning another Lean version can still
# install it at runtime (into the container layer; re-downloaded after a rebuild).
RUN set -eux; \
    cd /tmp; \
    curl -sSfL -o elan.tar.gz \
        "https://github.com/leanprover/elan/releases/latest/download/elan-$(uname -m)-unknown-linux-gnu.tar.gz"; \
    tar -xzf elan.tar.gz; \
    ./elan-init -y --no-modify-path --default-toolchain "leanprover/lean4:${LEAN_VERSION}"; \
    rm -f elan.tar.gz elan-init; \
    chmod -R a+rwX "${ELAN_HOME}"; \
    lean --version

# Mathlib with its prebuilt cache. .lean-path records the search path, so the REPL
# and lean-mathlib can find Mathlib without running lake at runtime.
RUN set -eux; \
    mkdir -p /opt/lean/lab; \
    cd /opt/lean/lab; \
    printf 'name = "lab"\n\n[[require]]\nname = "mathlib"\ngit = "https://github.com/leanprover-community/mathlib4"\nrev = "%s"\n' \
        "${LEAN_VERSION}" > lakefile.toml; \
    echo "leanprover/lean4:${LEAN_VERSION}" > lean-toolchain; \
    MATHLIB_NO_CACHE_ON_UPDATE=1 lake update; \
    lake exe cache get; \
    lake env printenv LEAN_PATH > .lean-path

RUN set -eux; \
    git clone --depth 1 --branch "${LEAN_VERSION}" https://github.com/leanprover-community/repl /opt/lean/repl; \
    cd /opt/lean/repl; \
    lake build

# %%lean magic (load with %load_ext lean_magic), lean-mathlib, and the README example.
COPY lean/lean_magic.py /opt/lean/python/lean_magic.py
COPY lean/Pythagoras.lean /opt/lean/examples/Pythagoras.lean
COPY --chmod=0755 <<'EOF' /usr/local/bin/lean-mathlib
#!/usr/bin/env bash
# Run Lean with the image's Mathlib on the search path, e.g. `lean-mathlib Proof.lean`
# to check a file, or `lean-mathlib --run Main.lean` to run its `main`.
export LEAN_PATH="$(cat /opt/lean/lab/.lean-path)${LEAN_PATH:+:$LEAN_PATH}"
exec lean "$@"
EOF

# Register the magic's folder with Python, then compile the example and load Mathlib
# through the REPL. A Lean/Mathlib bump that breaks either fails the build here.
RUN set -eux; \
    echo /opt/lean/python > "$(python -c 'import site; print(site.getsitepackages()[0])')/lean-lab.pth"; \
    python -c 'import lean_magic'; \
    lean-mathlib /opt/lean/examples/Pythagoras.lean; \
    printf '{"cmd": "import Mathlib"}\n\n' > /tmp/req.json; \
    LEAN_PATH="$(cat /opt/lean/lab/.lean-path)" /opt/lean/repl/.lake/build/bin/repl < /tmp/req.json > /tmp/repl.out; \
    grep -q '"env": 0' /tmp/repl.out; \
    rm /tmp/req.json /tmp/repl.out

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

# --- Command-line extras from Debian -------------------------------------------
# One apt install; --no-install-recommends keeps graphical dependencies out.
# ca-certificates lets Debian's git use HTTPS. PATH is reset for apt so package
# scripts run Debian's tools, not the activated conda env's.
USER root
RUN env PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin sh -c '\
        apt-get update \
        && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            ca-certificates git tmux vim pv rsync figlet cowsay \
        && rm -rf /var/lib/apt/lists/*'
USER $MAMBA_USER

# --- JupyterLab: widget messages on the kernel's main thread --------------------
# Since 4.4, JupyterLab sends widget messages (sliders, @interact) to a kernel
# subshell, which ipykernel 7 runs in a second thread. Sage is not thread-safe:
# PARI's stack exists only in the main thread, so a callback that touches PARI
# (primes(), factor(), ...) segfaults. This restores the pre-4.4 behaviour. It sets
# the default only; Settings Editor > Kernels still overrides it. The schema check
# fails the build if a JupyterLab upgrade renames the setting.
RUN set -eux; \
    lab="${MAMBA_ROOT_PREFIX}/share/jupyter/lab"; \
    python -c 'import json, sys; json.load(open(sys.argv[1]))["properties"]["commsOverSubshells"]' \
        "$lab/schemas/@jupyterlab/apputils-extension/kernels-settings.json"; \
    mkdir -p "$lab/settings/overrides.d"; \
    printf '%s\n' '{"@jupyterlab/apputils-extension:kernels-settings": {"commsOverSubshells": "disabled"}}' \
        > "$lab/settings/overrides.d/math-lab.json"

# Container dotfiles live in the bind mount. The Jupyter runtime dir (sockets,
# connection files) and caches stay container-local. /usr/games holds cowsay.
ENV DATA_DIR=/data \
    HOME=/data/.state/home \
    PYTHONUSERBASE=/data/.state/home/.local \
    JUPYTER_RUNTIME_DIR=/tmp/jupyter-runtime \
    XDG_CACHE_HOME=/tmp/cache \
    USER=mathlab \
    PATH=/data/.state/home/.local/bin:${MAMBA_ROOT_PREFIX}/bin:${PATH}:/usr/games

WORKDIR /data
EXPOSE 8888
CMD ["start-math-lab"]