#!/usr/bin/env bats

# Bats is a testing framework for Bash
# Documentation https://bats-core.readthedocs.io/en/stable/
# Bats libraries documentation https://github.com/ztombol/bats-docs

# For local tests, install bats-core, bats-assert, bats-file, bats-support
# And run this in the add-on root directory:
#   bats ./tests/test.bats
# To exclude release tests:
#   bats ./tests/test.bats --filter-tags '!release'
# For debugging:
#   bats ./tests/test.bats --show-output-of-passing-tests --verbose-run --print-output-on-failure

setup() {
  set -eu -o pipefail

  # Override this variable for your add-on:
  export GITHUB_REPO=yanniboi/ddev-az-cli

  TEST_BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
  export BATS_LIB_PATH="${BATS_LIB_PATH}:${TEST_BREW_PREFIX}/lib:/usr/lib/bats"
  bats_load_library bats-assert
  bats_load_library bats-file
  bats_load_library bats-support

  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." >/dev/null 2>&1 && pwd)"
  export PROJNAME="test-$(basename "${GITHUB_REPO}")"
  mkdir -p "${HOME}/tmp"
  export TESTDIR="$(mktemp -d "${HOME}/tmp/${PROJNAME}.XXXXXX")"
  export DDEV_NONINTERACTIVE=true
  export DDEV_NO_INSTRUMENTATION=true
  export CI=true
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1 || true
  cd "${TESTDIR}"
  run ddev config --project-name="${PROJNAME}" --project-tld=ddev.site
  assert_success
  run ddev start -y
  assert_success
}

health_checks() {
  # az is installed and reachable through `ddev az`.
  run ddev az version --query '"azure-cli"' --output tsv
  assert_success
  assert_output --regexp '^[0-9]+\.[0-9]+\.[0-9]+'

  # It is on the default PATH too, for `ddev ssh` and `ddev exec`.
  run ddev exec 'command -v az'
  assert_success
  assert_output "/usr/bin/az"

  # The azure-devops extension, which handles PAT authentication, is installed.
  run ddev az extension list --query '[].name' --output tsv
  assert_success
  assert_output --partial "azure-devops"
}

# Checks for the persistent config and PAT authentication. The release test
# skips them until a release ships them.
login_checks() {
  # The az config directory is in the project, so config survives a restart.
  run ddev exec 'echo "$AZURE_CONFIG_DIR"'
  assert_success
  assert_output "/var/www/html/.ddev/azure"

  # Install creates the env file with placeholders, all commented out.
  assert_file_exists "${TESTDIR}/.ddev/.env.web.az-cli.local"
  run grep -c '^#AZURE_DEVOPS_EXT_PAT=$' "${TESTDIR}/.ddev/.env.web.az-cli.local"
  assert_output "1"
  run grep -c '^[^#]' "${TESTDIR}/.ddev/.env.web.az-cli.local"
  assert_output "0"

  # az-login stores the default organization and project there.
  run ddev exec 'printf "AZURE_DEVOPS_EXT_PAT=not-a-real-token\n" > /var/www/html/.ddev/.env.web.az-cli.local'
  assert_success
  run ddev restart -y
  assert_success
  run ddev exec 'echo "$AZURE_DEVOPS_EXT_PAT"'
  assert_output "not-a-real-token"
  # A fake token can't authenticate, but the defaults are saved first.
  run ddev az-login my-org MyProject
  assert_failure
  assert_output --partial "Using the PAT from AZURE_DEVOPS_EXT_PAT"
  run ddev restart -y
  assert_success
  run ddev az devops configure --list
  assert_success
  assert_output --partial "organization = https://dev.azure.com/my-org"
  assert_output --partial "project = MyProject"

  # Without a keyring, az devops login stores the PAT in the config directory.
  # keyring is preinstalled, because the web user can't pip install it.
  run ddev exec '/opt/az/bin/python3 -c "import sys; sys.path.insert(0, \"/opt/az-cli/extensions/azure-devops\"); import keyring"'
  assert_success

  # git ignores what az writes there, but not the ignore file itself.
  run git -C "${TESTDIR}" init -q
  assert_success
  run git -C "${TESTDIR}" check-ignore -q .ddev/azure/azuredevops/config
  assert_success
  run git -C "${TESTDIR}" check-ignore -q .ddev/azure/.gitignore
  assert_failure
}

removal_checks() {
  run ddev add-on remove az-cli
  assert_success
  assert_dir_not_exists "${TESTDIR}/.ddev/azure"
  assert_file_not_exists "${TESTDIR}/.ddev/docker-compose.az-cli.yaml"
  assert_file_not_exists "${TESTDIR}/.ddev/commands/web/az-login"
}

teardown() {
  set -eu -o pipefail
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1
  # Persist TESTDIR if running inside GitHub Actions. Useful for uploading test result artifacts
  # See example at https://github.com/ddev/github-action-add-on-test#preserving-artifacts
  if [ -n "${GITHUB_ENV:-}" ]; then
    [ -e "${GITHUB_ENV:-}" ] && echo "TESTDIR=${HOME}/tmp/${PROJNAME}" >> "${GITHUB_ENV}"
  else
    [ "${TESTDIR}" != "" ] && rm -rf "${TESTDIR}"
  fi
}

@test "install from directory" {
  set -eu -o pipefail
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks
  login_checks
  removal_checks
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${GITHUB_REPO}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks
}
