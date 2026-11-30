#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ "$GITHUB_REPOSITORY" == HZKTO76/SomePubCam && "$GITHUB_ACTOR" == HZKTO76 && "$GITHUB_TRIGGERING_ACTOR" == HZKTO76 && "$GITHUB_REF" == refs/heads/tooling/offline-40035 ]]
source_dir="$RUNNER_TEMP/cache-project"
mkdir -p "$source_dir"
bundle="$RUNNER_TEMP/bundle"
transfer="$GITHUB_WORKSPACE/transfer"
cert="$RUNNER_TEMP/transport.der"
cert_pem="$RUNNER_TEMP/transport.pem"
private_log="$RUNNER_TEMP/offline-prep.log"
mkdir -p "$bundle" "$transfer"
python3 - "$GITHUB_WORKSPACE/ci/toolchain-request.json" "$cert" "$source_dir" <<'PY'
import base64, json, pathlib, subprocess, sys
data=json.loads(pathlib.Path(sys.argv[1]).read_text())
assert data["package"] == "android-tools-40035"
value=base64.b64decode(data["recipient_certificate_der"],validate=True)
assert 400 < len(value) < 2000
pathlib.Path(sys.argv[2]).write_bytes(value)
PY
openssl x509 -inform DER -in "$cert" -out "$cert_pem"
seal() {
    openssl cms -encrypt -binary -aes-256-gcm -outform DER -in "$1" -out "$2" -recip "$cert_pem" -keyopt rsa_padding_mode:oaep
}
phase=bootstrap
trap 'result=$?; if ((result)); then printf "Input preparation failed at %s (exit %s).\n" "$phase" "$result" >&9; if test -f "$private_log"; then tail -n 110 "$private_log" > "$RUNNER_TEMP/diag"; seal "$RUNNER_TEMP/diag" "$transfer/diagnostics.cms"; fi; fi' EXIT
exec 9>&1
exec >>"$private_log" 2>&1
phase=sdk
sdkmanager --install 'ndk;27.2.12479018' 'cmake;3.22.1' 'platforms;android-36' 'build-tools;36.0.0' 'build-tools;35.0.0' 9>&-
printf 'Installed the pinned Android tools.\n' >&9
phase=gradle-dependency-cache
export GRADLE_USER_HOME="$bundle/gradle-home"
cp "$GITHUB_WORKSPACE/ci/toolchain-cache.gradle" "$source_dir/build.gradle"
printf "rootProject.name = 'AndroidToolchainCache'\n" > "$source_dir/settings.gradle"
printf 'android.useAndroidX=true\nandroid.enableJetifier=true\nandroid.jetifier.ignorelist=bcprov-jdk18on-.*\\.jar\n' > "$source_dir/gradle.properties"
mkdir -p "$bundle/gradle"
gradle_zip="$RUNNER_TEMP/gradle-8.11.1-bin.zip"
url=https://services.gradle.org/distributions/gradle-8.11.1-bin.zip
curl -fsSL --retry 3 "$url" -o "$gradle_zip"
digest="$(curl -fsSL --retry 3 "$url.sha256")"
[[ "$digest" =~ ^[a-f0-9]{64}$ ]]
echo "$digest  $gradle_zip" | sha256sum -c -
unzip -q "$gradle_zip" -d "$bundle/gradle"
cd "$source_dir"
export SOMECAM_AAPT2_VERSION="$(curl -fsSL --retry 3 https://dl.google.com/dl/android/maven2/com/android/tools/build/aapt2/maven-metadata.xml | sed -n 's|.*<version>\(8\.10\.1-[0-9]*\)</version>.*|\1|p' | tail -1)"
"$bundle/gradle/gradle-8.11.1/bin/gradle" --no-daemon --console=plain --max-workers=1 primeLocalApkInputs 9>&-
printf 'Fetched Gradle, AGP and Maven dependencies.\n' >&9
phase=native-source-archives
mkdir -p "$bundle/native-deps"
(
    cd "$bundle/native-deps"
    curl -fsSL --retry 3 https://storage.googleapis.com/aom-releases/libaom-3.15.1.tar.gz -o libaom-3.15.1.tar.gz
    curl -fsSL --retry 3 https://github.com/AOMediaCodec/libavif/archive/refs/tags/v1.4.2.tar.gz -o libavif-1.4.2.tar.gz
    printf '%s\n' \
      '8ca0c52746174603500f0adb6f2a215d69c9ca2aab2acb3caa06fb791d8d01bf  libaom-3.15.1.tar.gz' \
      '2b645287340ba5a631d268b551dc2d72bd73ac33335962dd36dcdb6d8366921d  libavif-1.4.2.tar.gz' | sha256sum -c -
)
phase=archive
mkdir -p "$bundle/sdk"/{ndk,cmake,platforms,build-tools} "$bundle/jdk"
for p in ndk/27.2.12479018 cmake/3.22.1 platforms/android-36 build-tools/36.0.0 build-tools/35.0.0 licenses; do
    mv "$ANDROID_HOME/$p" "$bundle/sdk/$p"
done
cp -a "$JAVA_HOME/." "$bundle/jdk/"
rm -rf -- "$bundle/gradle-home/daemon" "$bundle/gradle-home/notifications"
find "$bundle/gradle-home" -type f \( -name '*.lock' -o -name 'gc.properties' \) -delete
tar -C "$bundle" -cf - . | zstd -q -T2 -3 -o "$RUNNER_TEMP/input.tar.zst"
split --numeric-suffixes=0 --suffix-length=3 -b 36M "$RUNNER_TEMP/input.tar.zst" "$RUNNER_TEMP/input-part-"
shopt -s nullglob
parts=("$RUNNER_TEMP"/input-part-*)
[[ "${#parts[@]}" -ge 1 && "${#parts[@]}" -le 48 ]]
for p in "${parts[@]}"; do seal "$p" "$transfer/${p##*/}.cms"; done
python3 - "$RUNNER_TEMP/input.tar.zst" "$RUNNER_TEMP" "$RUNNER_TEMP/input-manifest.json" <<'PY'
import hashlib,json,pathlib,sys
archive,root,out=map(pathlib.Path,sys.argv[1:])
def digest(p):
    with p.open("rb") as f:
        return hashlib.file_digest(f,"sha256").hexdigest()
data={"archive_sha256":digest(archive),"parts":{p.name:digest(p) for p in sorted(root.glob("input-part-*"))}}
out.write_text(json.dumps(data))
PY
seal "$RUNNER_TEMP/input-manifest.json" "$transfer/input-manifest.cms"
printf 'Prepared %s encrypted input parts. No APK was built.\n' "${#parts[@]}" >&9
