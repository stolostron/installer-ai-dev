#!/bin/bash
set -e

mkdir -p /home/botuser/app
echo "installer-ai-dev" > /home/botuser/app/.instance-id

# Custom DNF installs must pin UBI repos; Dockerfile repo flags do not carry here.
# dnf --disableplugin=subscription-manager --disablerepo='*' --enablerepo='ubi-*' install -y --nodocs <package>

# Hermetic Konflux builds: this repository's artifacts.lock.yaml feeds the
# cachi2 prefetch ({"type":"generic","path":"."} entry). The envtest tarballs
# below come from /cachi2/output/deps/generic instead of GitHub. The
# setup-envtest go install is skipped — the module is not in the gomod
# prefetch and the existing runtime fallback covers it. Dockerfile.runner
# sources /cachi2/cachi2.env before this script runs.
hermetic_artifact() {
    local f="/cachi2/output/deps/generic/$1"
    [ -f "$f" ] && echo "$f"
}

# --- envtest assets -------------------------------------------------------
# The Installer squad repos run `make test` through controller-runtime envtest,
# which needs etcd + kube-apiserver + kubectl binaries at runtime. The `go`
# env preset ships Go and golangci-lint only, so pre-populate the setup-envtest
# asset store during the build. Versions mirror each repo's ENVTEST_K8S_VERSION:
#   multiclusterhub-operator 1.30
#   backplane-operator       1.35.0
#   discovery                1.25
ENVTEST_STORE=/home/botuser/.local/share/kubebuilder-envtest/k8s
ENVTEST_VERSIONS="1.35.0 1.30.0 1.25.0"

case "$(uname -m)" in
  x86_64|amd64)  ENVTEST_ARCH=amd64 ;;
  aarch64|arm64) ENVTEST_ARCH=arm64 ;;
  *) echo "WARNING: unsupported arch $(uname -m) for envtest assets" >&2; ENVTEST_ARCH=amd64 ;;
esac

mkdir -p "${ENVTEST_STORE}"
for version in ${ENVTEST_VERSIONS}; do
  target="${ENVTEST_STORE}/${version}-linux-${ENVTEST_ARCH}"
  if [ -d "${target}" ]; then
    continue
  fi

  envtest_archive="envtest-v${version}-linux-${ENVTEST_ARCH}.tar.gz"
  tmpdir="$(mktemp -d)"
  trap 'rm -rf -- "$tmpdir"' EXIT

  if [ -n "$(hermetic_artifact "${envtest_archive}")" ]; then
    # Hermetic: checksummed copy from the cachi2 prefetch
    cp "$(hermetic_artifact "${envtest_archive}")" "${tmpdir}/envtest.tar.gz"
  else
    url="https://github.com/kubernetes-sigs/controller-tools/releases/download/envtest-v${version}/${envtest_archive}"
    if ! curl -fsSL "${url}" -o "${tmpdir}/envtest.tar.gz"; then
      echo "WARNING: no envtest release for ${version}; ${url}" >&2
      rm -rf "${tmpdir}"
      continue
    fi
  fi

  tar -xzf "${tmpdir}/envtest.tar.gz" -C "${tmpdir}"
  mkdir -p "${target}"
  for binary in etcd kube-apiserver kubectl; do
    src="$(find "${tmpdir}" -type f -name "${binary}" | head -n 1)"
    if [ -z "${src}" ]; then
      echo "WARNING: ${binary} missing from envtest-v${version} archive" >&2
      continue
    fi
    install -m 0755 "${src}" "${target}/${binary}"
  done
  rm -rf "${tmpdir}"
done

chown -R botuser:botuser /home/botuser/.local/share/kubebuilder-envtest 2>/dev/null || true

# --- setup-envtest --------------------------------------------------------
# Repos build this into ./bin on demand, but not every cycle has a reachable
# module proxy. Provide a shared copy on PATH as a fallback.
#
# Skipped under hermetic builds: the module is not part of the gomod
# prefetch and go install would need the network. The existing warning
# covers it — repos fall back to building setup-envtest at cycle time.
if [ -f /cachi2/cachi2.env ]; then
  echo "NOTE: hermetic build; skipping setup-envtest go install (repos fetch it at cycle time)" >&2
elif command -v go >/dev/null 2>&1; then
  GOBIN=/usr/local/bin go install sigs.k8s.io/controller-runtime/tools/setup-envtest@release-0.19 || \
    echo "WARNING: setup-envtest install failed; repos will fetch it at cycle time" >&2
else
  echo "WARNING: go not on PATH during setup.sh; skipping setup-envtest install" >&2
fi

echo "Instance setup complete: installer-ai-dev"
