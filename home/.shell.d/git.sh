ghome() {
  GIT_PROJECT_ROOT=$(git rev-parse --show-toplevel)
  cd $GIT_PROJECT_ROOT
}

# Reconcile explicit plan PRs and prune after a successful fetch or pull.
# gprune refetches with --prune because a plain fetch keeps deleted remote refs.
git() {
  command git "$@" || return
  case ${1:-} in
    fetch|pull)
      if command -v agent-task >/dev/null 2>&1; then
        command agent-task reconcile || return
      fi
      command gprune --quiet || true
      ;;
  esac
}
