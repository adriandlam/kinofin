#!/bin/bash
# Runs LiveServerTests against that Jellyfin, straight and then through login-proxy.py, as from behind a login proxy.
set -euo pipefail

if [[ $# != 1 || ! $1 =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    echo "Usage: $0 <Jellyfin version>" >&2
    exit 2
fi
version=$1
# The download is named 12.4; the server it holds calls itself 12.4.0.
reported=$version
[[ $reported == *.*.* ]] || reported+=.0
cd "$(dirname "$0")/.."

ffmpeg=$(command -v ffmpeg)
dir=$(mktemp -d /tmp/kinofin-live.XXXXXXXX)
server_pid=
proxy_pid=
cleanup() {
    local status=$? attempt
    trap - EXIT
    [[ -z $proxy_pid ]] || kill "$proxy_pid" 2>/dev/null || true
    if [[ -n $server_pid ]]; then
        kill "$server_pid" 2>/dev/null || true
        for ((attempt = 0; attempt < 10; attempt++)); do
            kill -0 "$server_pid" 2>/dev/null || break
            sleep 1
        done
        kill -KILL "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    if [[ $status != 0 && -f $dir/server.log ]]; then
        tail -n 80 "$dir/server.log" >&2
    fi
    rm -rf "$dir"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

archive="jellyfin_${version}-arm64.tar.xz"
# Older releases have moved from files/ to archive/.
for root in files archive; do
    url="https://repo.jellyfin.org/$root/server/macos/stable/v${version}/arm64/${archive}"
    status=$(curl --disable --silent --show-error --location --retry 3 --retry-all-errors --max-time 300 --write-out '%{http_code}' \
        "$url" -o "$dir/$archive")
    [[ $status == 404 ]] || break
done
[[ $status == 200 ]] || { echo "Could not download Jellyfin $version (HTTP $status)" >&2; exit 1; }
for suffix in sha256sum sha256; do
    status=$(curl --disable --silent --show-error --location --retry 3 --retry-all-errors --max-time 30 --write-out '%{http_code}' \
        "$url.$suffix" -o "$dir/checksum")
    case $status in
        404) continue ;;
        200)
            read -r checksum _ <<< "$(head -n 1 "$dir/checksum" | tr -d '\r')"
            [[ $checksum =~ ^[0-9a-fA-F]{64}$ ]]
            (cd "$dir" && printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 --check)
            break ;;
        *) echo "Could not check for Jellyfin's published checksum (HTTP $status)" >&2; exit 1 ;;
    esac
done

mkdir -p "$dir/server" "$dir/config"
tar -xf "$dir/$archive" -C "$dir/server"
rm "$dir/$archive"
jellyfin=$(find "$dir/server" -type f -name jellyfin -print -quit)
[[ -x $jellyfin ]]
# 10.10's program isn't signed, and macOS ends an unsigned arm64 program at once. Signed outside its folder, which
# codesign takes for a bundle with unsigned parts.
if ! codesign --display "$jellyfin" 2>/dev/null; then
    mv "$jellyfin" "$dir/program"
    codesign --force --sign - "$dir/program"
    mv "$dir/program" "$jellyfin"
fi
port=$(ruby -rsocket -e 'TCPServer.open("127.0.0.1", 0) { |server| puts server.addr[1] }')
base="http://127.0.0.1:$port"
cat > "$dir/config/network.xml" <<EOF
<NetworkConfiguration>
  <InternalHttpPort>$port</InternalHttpPort>
  <LocalNetworkAddresses><string>127.0.0.1</string></LocalNetworkAddresses>
  <EnableIPv6>false</EnableIPv6>
  <EnableRemoteAccess>false</EnableRemoteAccess>
</NetworkConfiguration>
EOF
cat > "$dir/config/system.xml" <<'EOF'
<ServerConfiguration>
  <QuickConnectAvailable>true</QuickConnectAvailable>
</ServerConfiguration>
EOF

movies="$dir/Movies"
show="$dir/Shows/Harbour Stories"
amber="$movies/Amber Harbour (2020)/Amber Harbour (2020)"
winter="$movies/Winter Harbour (2021)/Winter Harbour (2021)"
mkdir -p "$(dirname "$amber")" "$(dirname "$winter")" "$show/Season 01"
make_video() {
    "$ffmpeg" -nostdin -hide_banner -loglevel error \
        -f lavfi -i 'color=c=black:s=320x180:r=12' -f lavfi -i 'anullsrc=r=48000:cl=stereo' \
        -t "$1" -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -movflags +faststart "$2"
}
make_video 600 "$amber.mp4"
make_video 12 "$winter.mp4"
for episode in 01 02 03; do
    cp "$winter.mp4" "$show/Season 01/Harbour Stories S01E$episode.mp4"
done
cat > "$amber.nfo" <<'EOF'
<movie>
  <title>Amber Harbour</title><year>2020</year>
  <genre>Drama</genre><genre>Mystery</genre><studio>Harbour Studio</studio>
  <actor><name>Harbour Actor</name><role>Captain</role><type>Actor</type></actor>
</movie>
EOF
cat > "$winter.nfo" <<'EOF'
<movie>
  <title>Winter Harbour</title><year>2021</year>
  <genre>Drama</genre><studio>Harbour Studio</studio>
  <actor><name>Harbour Actor</name><role>Captain</role><type>Actor</type></actor>
</movie>
EOF
cat > "$show/tvshow.nfo" <<'EOF'
<tvshow><title>Harbour Stories</title></tvshow>
EOF

# Block outbound HTTP(S), including background plugin catalog checks, while allowing loopback.
(
    cd "$(dirname "$jellyfin")"
    export http_proxy=http://127.0.0.1:1 https_proxy=http://127.0.0.1:1 no_proxy=127.0.0.1
    export HTTP_PROXY=$http_proxy HTTPS_PROXY=$https_proxy NO_PROXY=$no_proxy
    exec "$jellyfin" --nowebclient --datadir "$dir/data" --cachedir "$dir/cache" \
        --configdir "$dir/config" --logdir "$dir/logs" --ffmpeg "$ffmpeg"
) > "$dir/server.log" 2>&1 &
server_pid=$!

api() {
    local path=$1
    shift
    curl --disable --noproxy '*' --fail --silent --show-error --max-time 10 "$@" "$base$path"
}
wait_for() {
    local description=$1 seconds=$2 deadline
    shift 2
    deadline=$((SECONDS + seconds))
    until "$@"; do
        if ! kill -0 "$server_pid" 2>/dev/null || ((SECONDS >= deadline)); then
            echo "Jellyfin $version did not finish $description" >&2
            return 1
        fi
        sleep 2
    done
}
server_ready() {
    # Check the listener belongs to our process before sending any wizard requests.
    lsof -nP -a -p "$server_pid" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | grep -Fxq "n127.0.0.1:$port" || return 1
    api /System/Info/Public 2>/dev/null | ruby -rjson -e \
        'exit JSON.parse(STDIN.read).fetch("Version").split(".").first(3).join(".") == ARGV[0]' "$reported" 2>/dev/null
}

wait_for startup 90 server_ready
username=LiveTester
password=$(openssl rand -hex 24)
authorization='MediaBrowser Client="Kinofin Setup", Device="CI", DeviceId="KinofinSetup", Version="1.0"'
post_json() {
    local path=$1 body=$2
    printf '%s' "$body" | api "$path" -X POST -H "Authorization: $authorization" \
        -H 'Content-Type: application/json' --data-binary @-
}
post_json /Startup/Configuration '{"UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"}'
api /Startup/User >/dev/null
post_json /Startup/User "{\"Name\":\"$username\",\"Password\":\"$password\"}"
post_json /Startup/RemoteAccess '{"EnableRemoteAccess":false,"EnableAutomaticPortMapping":false}'
api /Startup/Complete -X POST >/dev/null
session=$(post_json /Users/AuthenticateByName "{\"Username\":\"$username\",\"Pw\":\"$password\"}")
token=$(ruby -rjson -e 'puts JSON.parse(STDIN.read).fetch("AccessToken")' <<< "$session")
[[ -n $token ]]
authorization+=", Token=\"$token\""
user_id=$(ruby -rjson -e 'puts JSON.parse(STDIN.read).fetch("User").fetch("Id")' <<< "$session")
policy=$(ruby -rjson -e '
  policy = JSON.parse(STDIN.read).fetch("User").fetch("Policy")
  policy["IsHidden"] = false
  puts JSON.generate(policy)' <<< "$session")
post_json "/Users/$user_id/Policy" "$policy"

add_library() {
    local name=$1 type=$2 path=$3 options
    # Disable the remote fetchers the server advertises for each item type. Local NFO readers are separate.
    options=$(api "/Libraries/AvailableOptions?libraryContentType=$type&isNewLibrary=true" \
        -H "Authorization: $authorization" | ruby -rjson -e '
          types = JSON.parse(STDIN.read).fetch("TypeOptions").map do |item|
            { Type: item.fetch("Type"),
              DisabledMetadataFetchers: Array(item["MetadataFetchers"]).map { |f| f.fetch("Name") },
              DisabledImageFetchers: Array(item["ImageFetchers"]).map { |f| f.fetch("Name") } }
          end
          puts JSON.generate(LibraryOptions: {
            PathInfos: [{ Path: ARGV.fetch(0) }], EnableRealtimeMonitor: false, TypeOptions: types
          })' "$path")
    post_json "/Library/VirtualFolders?name=$name&collectionType=$type&refreshLibrary=false" "$options"
}
add_library Movies movies "$movies"
add_library Shows tvshows "$dir/Shows"
api /Library/Refresh -X POST -H "Authorization: $authorization" >/dev/null

library_ready() {
    api /ScheduledTasks -H "Authorization: $authorization" | ruby -rjson -e '
      scan = JSON.parse(STDIN.read).find { |task| task["Key"] == "RefreshLibrary" }
      exit scan&.fetch("State") == "Idle" && scan.dig("LastExecutionResult", "Status") == "Completed"' || return 1
    api '/Items?recursive=true&includeItemTypes=Movie,Series,Episode' -H "Authorization: $authorization" | \
        ruby -rjson -e '
          items = JSON.parse(STDIN.read).fetch("Items").group_by { |item| item.fetch("Type") }
          exit Array(items["Movie"]).map { |item| item["Name"] }.sort == ["Amber Harbour", "Winter Harbour"] &&
            Array(items["Series"]).map { |item| item["Name"] } == ["Harbour Stories"] &&
            Array(items["Episode"]).map { |item| item["IndexNumber"] }.compact.sort == [1, 2, 3]'
}
wait_for 'scanning the fixture library' 180 library_ready
api /Sessions/Logout -X POST -H "Authorization: $authorization" >/dev/null

live_tests() {
    KINOFIN_LIVE_SERVER="$1" KINOFIN_LIVE_USER="$username" KINOFIN_LIVE_PASSWORD="$password" \
        swift test --package-path Packages/KinofinKit --filter LiveServerTests
}
live_tests "$base"

# The proxy lets nothing in without its header, and shows a certificate only this run trusts: whatever a new request
# forgets of the two fails here.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=jellyfin.test \
    -keyout "$dir/proxy.key" -out "$dir/proxy.crt" 2>/dev/null
secret=$(openssl rand -hex 24)
python3 scripts/login-proxy.py "$port" "$dir/proxy.crt" "$dir/proxy.key" X-Live-Test "$secret" > "$dir/proxy.port" &
proxy_pid=$!
wait_for 'getting its login proxy' 20 test -s "$dir/proxy.port"
KINOFIN_LIVE_HEADER="$secret" \
    KINOFIN_LIVE_CERTIFICATE=$(openssl x509 -in "$dir/proxy.crt" -outform DER | shasum -a 256 | cut -d ' ' -f 1) \
    live_tests "https://127.0.0.1:$(< "$dir/proxy.port")"
