#!/bin/zsh
# Exercise the system scp client with a stand-in ssh. The SFTP server talks
# only over stdio inside our temporary directory, with no login or network.
#   tests/copy-test.sh LIBERTTY_BINARY
set -eu
L=$1
L=${L:A}
T=$(mktemp -d /tmp/libertty-copy.XXXXXXXX)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/local/site/pages" "$T/remote" "$T/local/download" "$T/config/libertty" "$T/data"
export LIBERTTY_DATA_DIR="$T/data" LIBERTTY_DAEMON_SOCKET="$T/d.sock" XDG_CONFIG_HOME="$T/config" \
    LIBERTTY_SSH="$T/fake ssh" LIBERTTY_SSH_CONFIG="$T/ssh config" FAKE_REMOTE="$T/remote" FAKE_LOG="$T/log"
unset LIBERTTY_SESSION
cat > "$LIBERTTY_SSH" <<'SSH'
#!/bin/sh
printf '%s\n' "$@" >> "$FAKE_LOG"
for arg in "$@"; do
    [ "$arg" != "-G" ] || exit 0
done
[ "$arg" = sftp ] || exit 1
cd "$FAKE_REMOTE" || exit 1
exec /usr/libexec/sftp-server
SSH
chmod +x "$LIBERTTY_SSH"
echo "ProxyCommand /usr/bin/false" > "$LIBERTTY_SSH_CONFIG"
python3 -I -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/agent socket"
printf 'ssh-agent = %s\nssh-proxy = socks5://proxy.invalid:1080\n' "$T/agent socket" > "$T/config/libertty/config"
cd "$T/local"
name='报告 1;$(touch unexpected).txt'
printf 'a\0b\n' > "$name"
echo dash > ./-O
echo site > site/pages/a.html
"$L" +cp --host dev.invalid -- "$name" -O :.
cmp "$name" "$T/remote/$name"
cmp ./-O "$T/remote/-O"
grep -Fq -- "$LIBERTTY_SSH_CONFIG" "$FAKE_LOG"
grep -Fq -- "IdentityAgent=\"$T/agent socket\"" "$FAKE_LOG"
grep -Fq -- "+proxy-connect" "$FAKE_LOG"
echo 'ok    upload, SSH config, IdentityAgent and proxy'

"$L" +cp "dev.invalid:$name" 'dev.invalid:-O' download/
cmp "$name" "download/$name"
cmp ./-O download/-O
[[ ! -e unexpected && ! -e "$T/remote/unexpected" ]]
echo 'ok    download multiple files with spaces, Unicode and metacharacters'

"$L" +cp -r site dev.invalid:.
"$L" +cp --host dev.invalid -r :site download/
cmp site/pages/a.html download/site/pages/a.html
echo 'ok    recursive upload and download'

expect_status() {
    local expected=$1 result=0
    shift
    "$L" "$@" > /dev/null 2>&1 || result=$?
    [[ $result == $expected ]] || { echo "FAIL  $* exited $result, expected $expected"; exit 1; }
}
expect_status 1 +cp --host dev.invalid :missing .
expect_status 1 +cp site dev.invalid:.
expect_status 1 +open --host dev.invalid missing.md
echo 'ok    transfer failures'

: > "$FAKE_LOG"
expect_status 2 +cp local local
expect_status 2 +cp a :path
expect_status 2 +cp --host dev.invalid local other.invalid:path
expect_status 2 +cp -- a -option:path
expect_status 2 +open --host dev.invalid --edit file.md
expect_status 2 +open --host dev.invalid https://example.invalid/
[[ ! -s "$FAKE_LOG" ]]
echo 'ok    invalid requests never reach ssh'

echo 'remote-control = false' >> "$T/config/libertty/config"
expect_status 1 +cp "$name" dev.invalid:.
expect_status 1 +open --host dev.invalid file.md
[[ ! -s "$FAKE_LOG" ]]
echo 'ok    remote-control policy'
echo 'copy: all passed'
