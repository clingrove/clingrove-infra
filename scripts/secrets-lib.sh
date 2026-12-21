# Shared secret code (CLG-254) for scripts/init-secrets.sh (make init, dev) and
# scripts/stack/create-secrets.sh (Swarm). POSIX sh: source it, do not run it.
#
#   . scripts/secrets-lib.sh
#
# Values are never printed: secrets_gen_value writes to stdout and the caller redirects it to
# a file.

# secrets_manifest_list <manifest>: one line "<name> <kind> <scope>" per entry of the
# manifest. kind: password, or key32 for a name ending in ":key32". scope: all, or dev for a
# name ending in ":dev" (dev stack only, never created on a server). The suffixes can be
# combined (name:key32:dev). Comments (#) and blank lines are skipped, CR characters
# removed. Fails on an invalid name or an unknown suffix.
secrets_manifest_list() {
  while IFS= read -r _sm_line || [ -n "$_sm_line" ]; do
    _sm_entry=$(printf '%s' "$_sm_line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    case "$_sm_entry" in
      ''|'#'*) continue ;;
    esac
    _sm_name=${_sm_entry%%:*}
    _sm_flags=${_sm_entry#"$_sm_name"}
    _sm_kind=password
    _sm_scope=all
    while [ -n "$_sm_flags" ]; do
      _sm_flags=${_sm_flags#:}
      _sm_flag=${_sm_flags%%:*}
      _sm_flags=${_sm_flags#"$_sm_flag"}
      case "$_sm_flag" in
        key32) _sm_kind=key32 ;;
        dev) _sm_scope=dev ;;
        *)
          echo "unknown suffix ':$_sm_flag' in '$_sm_entry' (known: :key32, :dev)" >&2
          return 1
          ;;
      esac
    done
    case "$_sm_name" in
      ''|*[!a-z0-9_]*)
        echo "invalid secret name: '$_sm_name' (must match [a-z0-9_]+)" >&2
        return 1
        ;;
    esac
    printf '%s %s %s\n' "$_sm_name" "$_sm_kind" "$_sm_scope"
  done <"$1"
}

# 32 random letters and digits.
secrets_gen_password() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-32
  else
    LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32
  fi
}

# 32 random bytes, base64 (44 characters).
secrets_gen_key32() {
  openssl rand -base64 32 | tr -d '\r\n'
}

# secrets_gen_value <password|key32>: a new value on stdout, without a trailing newline:
# 32 characters [A-Za-z0-9] (password) or 44 base64 characters (key32). Fails, writing
# nothing, if the value cannot be generated.
secrets_gen_value() {
  case "$1" in
    key32)
      if ! command -v openssl >/dev/null 2>&1; then
        echo "openssl is required to generate a :key32 value" >&2
        return 1
      fi
      _sg_value=$(secrets_gen_key32)
      _sg_length=44
      ;;
    password)
      _sg_value=$(secrets_gen_password)
      _sg_length=32
      ;;
    *)
      echo "unknown secret kind: $1" >&2
      return 1
      ;;
  esac
  if [ "${#_sg_value}" -ne "$_sg_length" ]; then
    _sg_value=
    echo "failed to generate a $1 value" >&2
    return 1
  fi
  printf '%s' "$_sg_value"
  _sg_value=
}
