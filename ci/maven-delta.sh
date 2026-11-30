#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ "$GITHUB_REPOSITORY" == HZKTO76/SomePubCam && "$GITHUB_ACTOR" == HZKTO76 && "$GITHUB_TRIGGERING_ACTOR" == HZKTO76 && "$GITHUB_REF" == refs/heads/tooling/offline-40035 ]]
mkdir -p "$RUNNER_TEMP/maven" "$GITHUB_WORKSPACE/transfer"
python3 - "$RUNNER_TEMP/maven" <<'PY'
from pathlib import Path
import subprocess, sys, xml.etree.ElementTree as ET
root=Path(sys.argv[1])
names=('databinding-runtime','databinding-adapters','viewbinding','databinding-compiler','databinding-common','databinding-compiler-common')
for name in names:
    target=root/'androidx'/'databinding'/name/'8.10.1'
    target.mkdir(parents=True,exist_ok=True)
    url='https://dl.google.com/dl/android/maven2/androidx/databinding/'+name+'/8.10.1/'+name+'-8.10.1'
    pom=target/(name+'-8.10.1.pom')
    def fetch(extension, output, required):
        cmd=['curl','-fsSL','--retry','2',url+'.'+extension,'-o',str(output)]
        result=subprocess.run(cmd,check=required,capture_output=not required)
        if result.returncode: output.unlink(missing_ok=True)
    fetch('pom',pom,True)
    tree=ET.parse(pom).getroot()
    packaging=tree.findtext('{*}packaging') or 'jar'
    if packaging!='pom':
        assert packaging in ('aar','jar')
        fetch(packaging,target/(name+'-8.10.1.'+packaging),True)
    fetch('module',target/(name+'-8.10.1.module'),False)
print('Fetched the six pinned AndroidX Data Binding components.')
PY
base64 -d "$GITHUB_WORKSPACE/ci/maven-recipient.b64" > "$RUNNER_TEMP/recipient.der"
openssl x509 -inform DER -in "$RUNNER_TEMP/recipient.der" -out "$RUNNER_TEMP/recipient.pem"
tar -C "$RUNNER_TEMP" -czf "$RUNNER_TEMP/maven-delta.tar.gz" maven
openssl cms -encrypt -binary -aes-256-gcm -outform DER -in "$RUNNER_TEMP/maven-delta.tar.gz" -out "$GITHUB_WORKSPACE/transfer/maven-delta.cms" -recip "$RUNNER_TEMP/recipient.pem" -keyopt rsa_padding_mode:oaep
