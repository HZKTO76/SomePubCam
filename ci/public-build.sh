#!/usr/bin/env bash
set -euo pipefail
umask 077

# Published as ci/public-build.sh in SomePubCam, outside the private source checkout.
mode=${1:-}
case "$mode" in resolve|checkout|host|build|stage|seal|unseal|diagnostics|release|await-host|telegram|cleanup|self-test) ;; *) exit 2 ;; esac

# Only these controller-owned phase identifiers may enter a public error.
report_failure() {
    local phase=controller result=${2:-1}
    if [[ -f "$1" && ! -L "$1" ]]; then
        IFS= read -r phase < "$1" || true
    fi
    # A failed gradle phase names its kind from fixed markers of the private log: an identifier of this list, never the log's text
    if [[ "$phase" == gradle && -f "${3:-}" && ! -L "${3:-}" ]]; then
        if grep -q 'There were failing tests' "$3"; then phase=gradle-tests
        elif grep -q 'Compilation failed\|Compilation error\|compileDebugJavaWithJavac' "$3" && grep -q 'FAILED' "$3"; then phase=gradle-compile
        elif grep -q 'Could not resolve\|Could not GET\|Could not download' "$3"; then phase=gradle-deps
        elif grep -q 'A problem occurred configuring\|A problem occurred evaluating\|Could not compile build file' "$3"; then phase=gradle-config
        elif grep -q 'Native worker\|buildScamNeuralWorker\|externalNativeBuild\|CMake' "$3" && grep -q 'FAILED' "$3"; then phase=gradle-native
        elif ! grep -q 'Welcome to Gradle\|> Task\|BUILD' "$3"; then phase=gradle-start
        fi
    fi
    case "$phase" in
        controller|source|checkout|preflight|gradle|gradle-tests|gradle-compile|gradle-deps|gradle-config|gradle-native|gradle-start|native-packaging|native-elf|native-xml|native-r8|packaging|signature|host|host-gate|publication|seal|telegram) ;;
        *) phase=controller ;;
    esac
    if [[ ! "$result" =~ ^[1-9][0-9]{0,2}$ ]] || (( result > 255 )); then result=1; fi
    printf '::error::SomeCam stage failed (phase=%s; exit=%s); private diagnostics were not published.\n' "$phase" "$result"
}

mark_phase() {
    printf '%s\n' "$1" > "$phase_file"
}

check_stage() {
    python3 - "$1" <<'PY'
import hashlib, pathlib, re, sys
p = pathlib.Path(sys.argv[1])
files = list(p.iterdir())
apks = [f for f in files if re.fullmatch(r'SomeCam-[A-Za-z0-9._-]+-[0-9]+-SCAM\.apk', f.name)]
if len(files) != 2 or len(apks) != 1 or {f.name for f in files} != {apks[0].name, 'SHA256SUMS.txt'}:
    raise SystemExit('Unexpected publication files')
if any(f.is_symlink() or not f.is_file() for f in files):
    raise SystemExit('Unsafe publication file')
expected = hashlib.sha256(apks[0].read_bytes()).hexdigest() + '  ' + apks[0].name + '\n'
if (p / 'SHA256SUMS.txt').read_text() != expected:
    raise SystemExit('APK digest differs')
PY
}

# The run's artifact is public in this public repository (any signed-in GitHub user can download it): the checked APK and
# its SHA256SUMS.txt are stored only sealed - AES-256-CBC, PBKDF2-SHA256 600000 rounds, a key derived from the bot token
# secret that only this repository's runs hold. The digests in SHA256SUMS.txt and the delivery request still pin the APK.
artifact_pass() {
    : "${TELEGRAM_BOT_TOKEN:?Missing bot token secret}"
    python3 -c 'import hmac, os, sys; sys.stdout.write(hmac.new(os.environ["TELEGRAM_BOT_TOKEN"].encode(), b"somecam sealed artifact v1", "sha256").hexdigest())'
}

seal_dir() {   # <checked dir> <empty sealed dir> <name>
    local pass
    pass=$(artifact_pass)
    [[ -n $pass && ! -e "$2/$3" ]] || return 1
    mkdir -p -- "$2"
    tar -C "$1" -cf - SHA256SUMS.txt $(cd "$1" && ls ./*-SCAM.apk | sed 's#^\./##') |
        SOMECAM_ARTIFACT_PASS="$pass" openssl enc -aes-256-cbc -salt -pbkdf2 -iter 600000 -md sha256 \
            -pass env:SOMECAM_ARTIFACT_PASS -out "$2/$3"
}

unseal_dir() {   # <sealed dir with one .sealed file> <absent output dir>
    local pass sealed
    pass=$(artifact_pass)
    sealed=("$1"/*.sealed)
    [[ -n $pass && ${#sealed[@]} -eq 1 && -f ${sealed[0]} && ! -L ${sealed[0]} && ! -e $2 ]] || return 1
    mkdir -p -- "$2"
    SOMECAM_ARTIFACT_PASS="$pass" openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -md sha256 \
        -pass env:SOMECAM_ARTIFACT_PASS -in "${sealed[0]}" | tar -C "$2" --no-same-owner --no-same-permissions -xf - \
        --exclude='*/*' --exclude='.*'
    check_stage "$2"
}

if [[ "$mode" == self-test ]]; then
    fixture=$(mktemp -d)
    trap 'rm -rf -- "$fixture"' EXIT
    stage="$fixture/stage"
    mkdir "$stage" "$fixture/bin"
    printf 'fixture APK' > "$stage/SomeCam-0.98-31306-SCAM.apk"
    (cd "$stage" && sha256sum *.apk > SHA256SUMS.txt)
    check_stage "$stage"
    printf 'private source canary' > "$stage/Source.java"
    if check_stage "$stage" >/dev/null 2>&1; then exit 1; fi
    rm "$stage/Source.java"
    printf 'bad digest' > "$stage/SHA256SUMS.txt"
    if check_stage "$stage" >/dev/null 2>&1; then exit 1; fi
    (cd "$stage" && sha256sum *.apk > SHA256SUMS.txt)
    mv "$stage/SomeCam-0.98-31306-SCAM.apk" "$fixture/real.apk"
    ln -s ../real.apk "$stage/SomeCam-0.98-31306-SCAM.apk"
    if check_stage "$stage" >/dev/null 2>&1; then exit 1; fi
    cat > "$fixture/bin/gh" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
    'api repos/HZKTO76/SomePrivCam')
        printf '{"id":1471367794,"private":true,"full_name":"HZKTO76/SomePrivCam"}\n' ;;
    'api repos/HZKTO76/SomePrivCam/git/commits/1111111111111111111111111111111111111111')
        printf '{"sha":"1111111111111111111111111111111111111111"}\n' ;;
    'api repos/HZKTO76/SomePrivCam/contents/app/test-build.txt?ref=1111111111111111111111111111111111111111')
        printf '{"content":"Mgo=\\n","encoding":"base64"}\n' ;;
    *) exit 99 ;;
esac
MOCK
    chmod +x "$fixture/bin/gh"
    self=$(realpath "${BASH_SOURCE[0]}")
    export PATH="$fixture/bin:$PATH" RUNNER_TEMP="$fixture" GITHUB_WORKSPACE="$fixture"
    export GITHUB_REPOSITORY=HZKTO76/SomePubCam GITHUB_REPOSITORY_ID=1471367048 GITHUB_REF=refs/heads/main
    export GITHUB_TRIGGERING_ACTOR=HZKTO76
    export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_OUTPUT="$fixture/outputs" SOMECAM_SOURCE_TOKEN=fixture
    if GITHUB_ACTOR=untrusted bash "$self" resolve >/dev/null 2>&1; then exit 1; fi
    if GITHUB_ACTOR=HZKTO76 GITHUB_TRIGGERING_ACTOR=untrusted bash "$self" resolve >/dev/null 2>&1; then exit 1; fi
    if GITHUB_ACTOR=HZKTO76 SOMECAM_SOURCE_REF='main; touch injected' bash "$self" resolve >/dev/null 2>&1; then exit 1; fi
    [[ ! -e "$fixture/outputs" && ! -e "$fixture/injected" ]]
    mkdir "$fixture/ci"
    printf '{"schema":1,"source_commit":"1111111111111111111111111111111111111111","send_telegram":true}\n' > "$fixture/ci/build-request.json"
    GITHUB_ACTOR=HZKTO76 GITHUB_EVENT_NAME=push GITHUB_RUN_NUMBER=27 bash "$self" resolve > "$fixture/resolve.log" 2>&1
    grep -q '^sha=1111111111111111111111111111111111111111$' "$fixture/outputs"
    grep -q '^version=40002$' "$fixture/outputs" # (test build 2 of app/test-build.txt, whatever the run number)
    if GITHUB_ACTOR=untrusted GITHUB_EVENT_NAME=push bash "$self" resolve >/dev/null 2>&1; then exit 1; fi
    if GITHUB_ACTOR=HZKTO76 GITHUB_EVENT_NAME=pull_request bash "$self" resolve >/dev/null 2>&1; then exit 1; fi
    printf '{"schema":1,"source_commit":"main; touch injected","send_telegram":true}\n' > "$fixture/ci/build-request.json"
    if GITHUB_ACTOR=HZKTO76 GITHUB_EVENT_NAME=push bash "$self" resolve >/dev/null 2>&1; then exit 1; fi
    [[ ! -e "$fixture/injected" ]]
    private="$fixture/somecam-source"
    mkdir -p "$private/tools/ci"
    printf '#!/usr/bin/env bash\necho PRIVATE_SOURCE_CANARY\necho PRIVATE_SOURCE_CANARY >&2\nexit 17\n' > "$private/tools/ci/host-native-a.sh"
    git init --quiet "$private"
    git -C "$private" add .
    git -C "$private" -c user.name=Fixture -c user.email=fixture@local.invalid commit --quiet -m fixture
    sha=$(git -C "$private" rev-parse HEAD)
    if GITHUB_ACTOR=HZKTO76 SOMECAM_SOURCE_SHA="$sha" SOMECAM_CHECK_LANE=native-a bash "$self" host > "$fixture/public.log" 2>&1; then exit 1; fi
    if grep -q PRIVATE_SOURCE_CANARY "$fixture/public.log"; then exit 1; fi
    grep -q PRIVATE_SOURCE_CANARY "$fixture/somecam-private-host.log"
    grep -Fxq '::error::SomeCam stage failed (phase=host; exit=17); private diagnostics were not published.' "$fixture/public.log"
    for phase in controller source checkout preflight gradle native-packaging native-elf native-xml native-r8 packaging signature host host-gate publication telegram; do
        printf '%s\n' "$phase" > "$fixture/phase"
        report_failure "$fixture/phase" 19 > "$fixture/phase-public.log"
        grep -Fxq "::error::SomeCam stage failed (phase=$phase; exit=19); private diagnostics were not published." "$fixture/phase-public.log"
    done
    printf 'PRIVATE_SOURCE_CANARY%%0A::error::injected\n' > "$fixture/phase"
    report_failure "$fixture/phase" PRIVATE_SOURCE_CANARY > "$fixture/phase-public.log"
    grep -Fxq '::error::SomeCam stage failed (phase=controller; exit=1); private diagnostics were not published.' "$fixture/phase-public.log"
    if grep -q 'PRIVATE_SOURCE_CANARY\|injected' "$fixture/phase-public.log"; then exit 1; fi
    cat > "$private/tools/ci/host-native-a.sh" <<'POISON'
#!/usr/bin/env bash
printf 'PRIVATE_SOURCE_CANARY%%0A::error::injected\n' > "$RUNNER_TEMP/somecam-phase-host"
echo PRIVATE_SOURCE_CANARY
echo PRIVATE_SOURCE_CANARY >&2
exit 23
POISON
    if GITHUB_ACTOR=HZKTO76 SOMECAM_SOURCE_SHA="$sha" SOMECAM_CHECK_LANE=native-a bash "$self" host > "$fixture/poison-public.log" 2>&1; then exit 1; fi
    grep -Fxq '::error::SomeCam stage failed (phase=controller; exit=23); private diagnostics were not published.' "$fixture/poison-public.log"
    if grep -q 'PRIVATE_SOURCE_CANARY\|injected' "$fixture/poison-public.log"; then exit 1; fi
    GITHUB_ACTOR=HZKTO76 bash "$self" cleanup
    [[ ! -e "$private" && ! -e "$fixture/somecam-private-host.log" && ! -e "$fixture/somecam-phase-host" ]]
    # sealing: the checked files come back byte for byte; another token, or a changed file, does not open
    mkdir -p "$fixture/seal-in"
    printf 'sealed fixture APK' > "$fixture/seal-in/SomeCam-0.98-31306-SCAM.apk"
    (cd "$fixture/seal-in" && sha256sum SomeCam-0.98-31306-SCAM.apk > SHA256SUMS.txt)
    TELEGRAM_BOT_TOKEN=fixture-token seal_dir "$fixture/seal-in" "$fixture/sealed" SomeCam-31306.sealed
    if grep -q 'sealed fixture APK' "$fixture/sealed/SomeCam-31306.sealed"; then exit 1; fi
    TELEGRAM_BOT_TOKEN=fixture-token unseal_dir "$fixture/sealed" "$fixture/seal-out"
    cmp "$fixture/seal-in/SomeCam-0.98-31306-SCAM.apk" "$fixture/seal-out/SomeCam-0.98-31306-SCAM.apk"
    if TELEGRAM_BOT_TOKEN=other-token unseal_dir "$fixture/sealed" "$fixture/seal-wrong" >/dev/null 2>&1; then exit 1; fi
    if [[ -n $(ls -A "$fixture/seal-wrong" 2>/dev/null) ]] && check_stage "$fixture/seal-wrong" >/dev/null 2>&1; then exit 1; fi
    echo 'PASS: publication/ref/context checks; allowlisted failure phases; private stdout/stderr stay out of public logs; cleanup; sealed artifact'
    exit
fi

[[ ${GITHUB_REPOSITORY:-} == HZKTO76/SomePubCam && ${GITHUB_REPOSITORY_ID:-} == 1471367048 &&
   ${GITHUB_ACTOR:-} == HZKTO76 && ${GITHUB_TRIGGERING_ACTOR:-} == HZKTO76 && ${GITHUB_REF:-} == refs/heads/main &&
   ( ${GITHUB_EVENT_NAME:-} == workflow_dispatch || ${GITHUB_EVENT_NAME:-} == push ) ]] || { echo 'Build context rejected'; exit 1; }
: "${RUNNER_TEMP:?}" "${GITHUB_WORKSPACE:?}"
source_dir="$RUNNER_TEMP/somecam-source"
key="$RUNNER_TEMP/somecam-release.jks"
askpass="$RUNNER_TEMP/somecam-askpass"
output="$GITHUB_WORKSPACE/public-out"
phase_file="$RUNNER_TEMP/somecam-phase-$mode"
if [[ "$mode" == cleanup ]]; then
    rm -rf -- "$source_dir"
    rm -rf -- "$RUNNER_TEMP/somecam-telegram"
    rm -f -- "$key" "$askpass" "$RUNNER_TEMP"/somecam-private-*.log "$RUNNER_TEMP"/somecam-phase-* "$RUNNER_TEMP/somecam-metadata.json"
    exit
fi

# No private tool stdout, compiler diagnostics, test reports or mapping enter a public log.
exec 9>&1
exec >>"$RUNNER_TEMP/somecam-private-$mode.log" 2>&1
mark_phase controller
trap 'result=$?; rm -f -- "$askpass" || true; if (( result )); then report_failure "$phase_file" "$result" "$RUNNER_TEMP/somecam-private-$mode.log" >&9; fi' EXIT
private_repo() {
    : "${SOMECAM_SOURCE_TOKEN:?Missing read-only source token}"
    GH_TOKEN="$SOMECAM_SOURCE_TOKEN" gh api repos/HZKTO76/SomePrivCam > "$RUNNER_TEMP/somecam-metadata.json" 9>&-
    python3 - "$RUNNER_TEMP/somecam-metadata.json" 9>&- <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
if r.get('id') != 1471367794 or r.get('private') is not True or r.get('full_name') != 'HZKTO76/SomePrivCam':
    raise SystemExit('Private source identity differs')
PY
}

if [[ "$mode" == resolve ]]; then
    mark_phase source
    if [[ -z ${SOMECAM_SOURCE_TOKEN:-} ]]; then
        printf '::error::Required repository secret SOMECAM_SOURCE_TOKEN is not configured.\n' >&9
        exit 1
    fi
    private_repo
    ref=${SOMECAM_SOURCE_REF:-}
    if [[ "$GITHUB_EVENT_NAME" == push ]]; then
        ref=$(python3 - "$GITHUB_WORKSPACE/ci/build-request.json" 9>&- <<'PY'
import json, re, sys
request = json.load(open(sys.argv[1]))
if (not isinstance(request, dict) or request.get('schema') != 1
        or type(request.get('send_telegram')) is not bool
        or (request['send_telegram'] is False and not isinstance(request.get('artifact_recipient'), str))
        or not isinstance(request.get('source_commit'), str)
        or not re.fullmatch('[0-9a-f]{40}', request['source_commit'])):
    raise SystemExit('Invalid build request')
print(request['source_commit'])
PY
        )
    fi
    [[ -z "$ref" || "$ref" =~ ^[0-9a-f]{40}$ ]] || exit 2
    endpoint="repos/HZKTO76/SomePrivCam/git/commits/$ref"
    [[ -n "$ref" ]] || endpoint=repos/HZKTO76/SomePrivCam/git/ref/heads/main
    GH_TOKEN="$SOMECAM_SOURCE_TOKEN" gh api "$endpoint" > "$RUNNER_TEMP/somecam-metadata.json" 9>&-
    sha=$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r.get("object",r)["sha"])' "$RUNNER_TEMP/somecam-metadata.json")
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || exit 2
    # versionCode 40000 + the test build number of the pinned commit's app/test-build.txt (owner, 2026-11-19: «Билды теперь меняй
    # по одному, вне зависимости от количества комитов»: one per delivery, not the run number - failed or repeated runs skip none)
    GH_TOKEN="$SOMECAM_SOURCE_TOKEN" gh api "repos/HZKTO76/SomePrivCam/contents/app/test-build.txt?ref=$sha" > "$RUNNER_TEMP/somecam-build-number.json" 9>&-
    build=$(python3 -c 'import base64,json,sys; r=json.load(open(sys.argv[1])); print(base64.b64decode(r["content"]).decode().strip())' "$RUNNER_TEMP/somecam-build-number.json")
    [[ "$build" =~ ^[1-9][0-9]{0,6}$ ]] || exit 2
    version=$((40000 + 10#$build))
    (( version > 40000 && version <= 2100000000 )) || exit 2
    printf 'sha=%s\nversion=%s\n' "$sha" "$version" >> "$GITHUB_OUTPUT"
    printf 'Selected source revision; versionCode %s.\n' "$version" >&9
    exit
fi

if [[ "$mode" == checkout ]]; then
    mark_phase checkout
    private_repo
    [[ ${SOMECAM_SOURCE_SHA:-} =~ ^[0-9a-f]{40}$ && ! -e "$source_dir" ]] || exit 2
    cat > "$askpass" <<'ASKPASS'
#!/usr/bin/env bash
case "$1" in *Username*) printf '%s\n' x-access-token ;; *Password*) printf '%s\n' "$SOMECAM_SOURCE_TOKEN" ;; *) exit 1 ;; esac
ASKPASS
    chmod 700 "$askpass"
    export GIT_ASKPASS="$askpass" GIT_TERMINAL_PROMPT=0
    git init --quiet "$source_dir" 9>&-
    git -C "$source_dir" -c credential.helper= fetch --quiet --no-tags --depth=1 https://github.com/HZKTO76/SomePrivCam.git "$SOMECAM_SOURCE_SHA" 9>&-
    git -C "$source_dir" checkout --quiet --detach FETCH_HEAD 9>&-
    [[ $(git -C "$source_dir" rev-parse HEAD) == "$SOMECAM_SOURCE_SHA" ]] || exit 1
    printf 'Pinned private source fetched.\n' >&9
    exit
fi

# An explicit chat request stores a short-lived CMS envelope for the supplied public certificate.
chat_request() {
    [[ "$GITHUB_EVENT_NAME" == push ]] && python3 -c '
import json, sys
request = json.load(open(sys.argv[1]))
sys.exit(request.get("send_telegram") is not False)
' "$GITHUB_WORKSPACE/ci/build-request.json"
}
chat_seal() {
    local cert
    cert=$(mktemp "$RUNNER_TEMP/somecam-recipient.XXXXXX")
    python3 - "$GITHUB_WORKSPACE/ci/build-request.json" "$cert" <<'PY_CERT'
import base64, json, pathlib, sys
value = json.load(open(sys.argv[1]))["artifact_recipient"]
if not isinstance(value, str) or len(value) > 4096:
    raise SystemExit("Invalid recipient certificate")
der = base64.b64decode(value, validate=True)
pathlib.Path(sys.argv[2]).write_bytes(
    b"-----BEGIN CERTIFICATE-----\n" + base64.encodebytes(der) + b"-----END CERTIFICATE-----\n"
)
PY_CERT
    openssl cms -encrypt -binary -aes-256-gcm -outform DER -out "$1" -recip "$cert" -keyopt rsa_padding_mode:oaep
    rm -f -- "$cert"
}
if [[ "$mode" == diagnostics ]]; then
    chat_request || exit 0
    if [[ -n ${SOMECAM_DIAGNOSTIC_LANE:-} ]]; then
        case "$SOMECAM_DIAGNOSTIC_LANE" in shaders|native-a|native-b|native-c|strip-trailers|codecs) ;; *) exit 2 ;; esac
        log="$RUNNER_TEMP/somecam-private-host.log"
        [[ -f "$log" && ! -L "$log" ]] || exit 0
        mkdir -p -- "$GITHUB_WORKSPACE/public-sealed"
        tail -n 120 "$log" |
            chat_seal "$GITHUB_WORKSPACE/public-sealed/SomeCam-host-$SOMECAM_DIAGNOSTIC_LANE.cms"
        exit
    fi
    [[ -f "$RUNNER_TEMP/somecam-phase-build" && $(cat "$RUNNER_TEMP/somecam-phase-build") == gradle ]] || exit 0
    mkdir -p -- "$GITHUB_WORKSPACE/public-sealed"
    python3 - "$source_dir" "$RUNNER_TEMP/somecam-private-build.log" <<'PY_ERRORS' |
import pathlib, re, sys, xml.etree.ElementTree as ET
source, log = map(pathlib.Path, sys.argv[1:])
for path in sorted((source / "app/build/test-results/testDebugUnitTest").glob("TEST-*.xml")):
    for case in ET.parse(path).getroot().iter("testcase"):
        for failure in case.findall("failure"):
            print(f"{case.get('classname')}.{case.get('name')}: {failure.get('type')}: {failure.get('message')}")
            print("\n".join((failure.text or "").splitlines()[:12]))
if log.is_file():
    for line in log.read_text(errors="replace").splitlines():
        if re.search(r"\.(?:java|kt):[0-9]+: error:|^> Task .* FAILED$", line):
            print(line)
PY_ERRORS
        chat_seal "$GITHUB_WORKSPACE/public-sealed/SomeCam-build-diagnostics.cms"
    exit
fi

if [[ "$mode" == stage || "$mode" == release ]]; then
    mark_phase publication
    check_stage "$output"
    if [[ "$mode" == release ]]; then
        [[ ${SOMECAM_VERSION_CODE:-} =~ ^[1-9][0-9]{0,9}$ ]] || exit 2
        gh release create "build-$SOMECAM_VERSION_CODE" --repo HZKTO76/SomePubCam --target "$GITHUB_SHA" \
            --title "SomeCam $SOMECAM_VERSION_CODE" --notes 'Изменение названия и оптимизация приложения.' "$output"/*
        printf 'Checked APK published in Releases.\n' >&9
    fi
    exit
fi

if [[ "$mode" == seal ]]; then
    mark_phase seal
    check_stage "$output"
    [[ ${SOMECAM_VERSION_CODE:-} =~ ^[1-9][0-9]{0,9}$ ]] || exit 2
    chat_request
    mkdir -p -- "$GITHUB_WORKSPACE/public-sealed"
    files=("$output"/*.apk)
    tar -C "$output" -cf - SHA256SUMS.txt "${files[0]##*/}" |
        chat_seal "$GITHUB_WORKSPACE/public-sealed/SomeCam-$SOMECAM_VERSION_CODE.cms"
    printf 'Checked APK sealed for the run storage.\n' >&9
    exit
fi

if [[ "$mode" == unseal ]]; then
    mark_phase publication
    unseal_dir "$GITHUB_WORKSPACE/public-sealed" "$output"
    printf 'Stored APK unsealed and checked.\n' >&9
    exit
fi

if [[ "$mode" == await-host ]]; then
    mark_phase host-gate
    check_stage "$output"
    python3 "$GITHUB_WORKSPACE/ci/await-host.py" 9>&-
    printf 'All host checks approved APK publication.\n' >&9
    exit
fi

if [[ "$mode" == telegram ]]; then
    if chat_request; then exit 0; fi
    mark_phase telegram
    check_stage "$output"
    [[ ${SOMECAM_SOURCE_SHA:-} =~ ^[0-9a-f]{40}$ && $(git -C "$source_dir" rev-parse HEAD) == "$SOMECAM_SOURCE_SHA" ]] || exit 2
    for name in TELEGRAM_BOT_TOKEN TELEGRAM_API_ID TELEGRAM_API_HASH; do
        if [[ -z ${!name:-} ]]; then
            printf '::error::Required Telegram secret %s is not configured.\n' "$name" >&9
            exit 1
        fi
    done
    python3 "$GITHUB_WORKSPACE/ci/check-telegram-build.py" \
        --publisher "$source_dir/tools/telegram_publish.py" 9>&-
    python3 -m venv "$RUNNER_TEMP/somecam-telegram" 9>&-
    "$RUNNER_TEMP/somecam-telegram/bin/pip" install --disable-pip-version-check -q \
        -r "$source_dir/tools/telegram-requirements.txt" 9>&-
    env -u SOMECAM_SOURCE_TOKEN -u GH_TOKEN -u GITHUB_OUTPUT -u GITHUB_STEP_SUMMARY -u GITHUB_ENV -u GITHUB_PATH \
        "$RUNNER_TEMP/somecam-telegram/bin/python" "$GITHUB_WORKSPACE/ci/telegram-build.py" \
        --source-dir "$source_dir" --output-dir "$output" --source-sha "$SOMECAM_SOURCE_SHA" 9>&-
    printf 'Checked APK delivered through Telegram bot.\n' >&9
    exit
fi

[[ ${SOMECAM_SOURCE_SHA:-} =~ ^[0-9a-f]{40}$ && $(git -C "$source_dir" rev-parse HEAD) == "$SOMECAM_SOURCE_SHA" ]] || exit 2
cd "$source_dir"
export GITHUB_SHA="$SOMECAM_SOURCE_SHA"
# Private tools do not need public workflow file-command channels.
unset GITHUB_OUTPUT GITHUB_STEP_SUMMARY GITHUB_ENV GITHUB_PATH
if [[ "$mode" == host ]]; then
    mark_phase host
    case ${SOMECAM_CHECK_LANE:-} in shaders|native-a|native-b|native-c|strip-trailers|codecs) ;; *) exit 2 ;; esac
    bash "tools/ci/host-$SOMECAM_CHECK_LANE.sh" 9>&-
    printf 'Host checks passed.\n' >&9
    exit
fi

mark_phase preflight
: "${SOMECAM_VERSION_CODE:?}" "${SOMECAM_SIGNING_KEYSTORE:?}" "${SOMECAM_KEYSTORE_PASSWORD:?}" "${ANDROID_HOME:?}"
[[ "$SOMECAM_VERSION_CODE" =~ ^[1-9][0-9]{0,9}$ && ! -e "$output" ]] || exit 2
export SOMECAM_VERSION_CODE
# The release key and its password stay out of the private checks' and Gradle's environment: only the packaging below gets them.
signing_keystore=$SOMECAM_SIGNING_KEYSTORE signing_password=$SOMECAM_KEYSTORE_PASSWORD
unset SOMECAM_SIGNING_KEYSTORE SOMECAM_KEYSTORE_PASSWORD
chmod +x gradlew
# Execute exactly the private workflow's existing build checks, without copying its log/artifact upload steps.
SOMECAM_BUILD_PHASE="$phase_file" python3 - 9>&- <<'PY'
from pathlib import Path
import os, subprocess
lines = Path('.github/workflows/build-test-apk.yml').read_text().splitlines()
names = ['Check fast worker launcher and SCAM diagnostic decoder', 'Check ZSL gyro exposure windows',
         'Check settings precision and algorithm availability', 'Check UI language (English defaults, Russian in values-ru, Java text through Lang)',
         'Build debug APK and run unit tests', 'Verify native packaging and settings']
for index, name in enumerate(names):
    phase = 'preflight' if index < 4 else 'gradle' if index == 4 else 'native-packaging'
    Path(os.environ['SOMECAM_BUILD_PHASE']).write_text(phase + '\n')
    start = lines.index('      - name: ' + name) + 1
    end = next((i for i in range(start, len(lines)) if lines[i].startswith('      - ') or lines[i].startswith('  host:')), len(lines))
    block = lines[start:end]
    run = next(i for i, line in enumerate(block) if line.startswith('        run:'))
    command = block[run].split('run:', 1)[1].strip()
    if command == '|':
        body = []
        for line in block[run + 1:]:
            if line.strip() and not line.startswith('          '): break
            body.append(line[10:] if line.startswith('          ') else '')
        command = '\n'.join(body)
    if '${{' in command: raise SystemExit('Unexpected workflow expression')
    subprocess.run(['bash', '-euo', 'pipefail', '-c', command], check=True)
PY
mark_phase packaging
aapt="$ANDROID_HOME/build-tools/36.0.0/aapt2"
templates=(app/build/outputs/apk/debug/*.apk)
[[ ${#templates[@]} == 1 && -f ${templates[0]} ]] || exit 1
badging=$("$aapt" dump badging "${templates[0]}" 9>&-)
[[ "$badging" != *application-debuggable* ]] || exit 1
name=$(printf '%s\n' "$badging" | sed -n "s/^package:.*versionName='\([^']*\)'.*/\1/p")
[[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,50}$ ]] || exit 1
printf '%s' "$signing_keystore" | base64 -d > "$key"
export SOMECAM_KEYSTORE="$key" SOMECAM_KEY_ALIAS="$(printf '\163\143\141\155\145\162\141')" SOMECAM_KEYSTORE_PASSWORD="$signing_password"
mkdir "$output"
python3 tools/package_scam_neural.py --template "${templates[0]}" \
    --apksigner "$ANDROID_HOME/build-tools/36.0.0/lib/apksigner.jar" \
    --output "$output/SomeCam-$name-$SOMECAM_VERSION_CODE-SCAM.apk" 9>&-
mark_phase signature
final_badging=$("$aapt" dump badging "$output"/*.apk 9>&-)
[[ "$final_badging" != *application-debuggable* ]] || exit 1
final_code=$(printf '%s\n' "$final_badging" | sed -n "s/^package:.*versionCode='\([^']*\)'.*/\1/p")
[[ "$final_code" == "$SOMECAM_VERSION_CODE" ]] || exit 1
"$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --print-certs "$output"/*.apk 9>&- | python3 -c '
import re,sys
signers = re.findall(r"^Signer #[0-9]+ certificate SHA-256 digest: (.+)$", sys.stdin.read(), re.M)
if signers != ["7b12875e8172311fecf217e0aa4b4d86d090ae01c50964047d2bae104d91e9d5"]:
    raise SystemExit("APK signer differs")
' 9>&-
(cd "$output" && sha256sum *.apk > SHA256SUMS.txt)
check_stage "$output"
cat "$output/SHA256SUMS.txt" >&9
printf 'SomeCam build and signature checks passed.\n' >&9

