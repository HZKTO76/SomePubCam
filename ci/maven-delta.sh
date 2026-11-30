#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ "$GITHUB_REPOSITORY" == HZKTO76/SomePubCam && "$GITHUB_ACTOR" == HZKTO76 && "$GITHUB_TRIGGERING_ACTOR" == HZKTO76 && "$GITHUB_REF" == refs/heads/tooling/offline-40035 ]]
url=https://services.gradle.org/distributions/gradle-8.11.1-bin.zip
curl -fsSL --retry 3 "$url" -o "$RUNNER_TEMP/gradle.zip"
hash="$(curl -fsSL --retry 3 "$url.sha256")"
[[ "$hash" =~ ^[a-f0-9]{64}$ ]]
echo "$hash  $RUNNER_TEMP/gradle.zip" | sha256sum -c -
unzip -q "$RUNNER_TEMP/gradle.zip" -d "$RUNNER_TEMP"
mkdir -p "$RUNNER_TEMP/project" "$GITHUB_WORKSPACE/transfer"
cp ci/databinding.gradle "$RUNNER_TEMP/project/build.gradle"
cp ci/databinding-settings.gradle "$RUNNER_TEMP/project/settings.gradle"
test -f "$ANDROID_HOME/platforms/android-36/android.jar" || sdkmanager 'platforms;android-36'
export GRADLE_USER_HOME="$RUNNER_TEMP/gradle-cache"
"$RUNNER_TEMP/gradle-8.11.1/bin/gradle" -p "$RUNNER_TEMP/project" --no-daemon --max-workers=1 --console=plain resolveMavenDelta
python3 - "$GRADLE_USER_HOME/caches/modules-2/files-2.1" "$RUNNER_TEMP/maven" <<'PY'
from pathlib import Path
from shutil import copyfile
import sys
source, target = map(Path, sys.argv[1:])
seen = 0
for f in source.glob('*/*/*/*/*'):
    if not f.is_file(): continue
    group, module, version, _, name=f.relative_to(source).parts
    dest=target.joinpath(*group.split('.'),module,version,name)
    dest.parent.mkdir(parents=True,exist_ok=True)
    if dest.exists(): assert dest.read_bytes()==f.read_bytes()
    else: copyfile(f,dest)
    seen+=1
assert seen>6
print(f'Collected {seen} public Maven files')
PY
base64 -d "$GITHUB_WORKSPACE/ci/maven-recipient.b64" > "$RUNNER_TEMP/recipient.der"
openssl x509 -inform DER -in "$RUNNER_TEMP/recipient.der" -out "$RUNNER_TEMP/recipient.pem"
tar -C "$RUNNER_TEMP" -czf "$RUNNER_TEMP/maven-delta.tar.gz" maven
openssl cms -encrypt -binary -aes-256-gcm -outform DER -in "$RUNNER_TEMP/maven-delta.tar.gz" -out "$GITHUB_WORKSPACE/transfer/maven-delta.cms" -recip "$RUNNER_TEMP/recipient.pem" -keyopt rsa_padding_mode:oaep

# Warm the Android library compile and compiler configurations.
