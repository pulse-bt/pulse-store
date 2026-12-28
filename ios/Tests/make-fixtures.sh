#!/bin/bash
# Throwaway certificates for the tests: they imitate the shape of Apple's files and are trusted by nobody.
set -euo pipefail
cd "$(dirname "$0")"; rm -rf Fixtures; mkdir Fixtures; cd Fixtures
O=${OPENSSL:-openssl}
$O req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 30 -subj "/CN=Test CA" 2>/dev/null
$O req -newkey rsa:2048 -nodes -keyout leaf.key -out leaf.csr -subj "/CN=Test Distribution (TESTTEAM01)/OU=TESTTEAM01" 2>/dev/null
printf 'keyUsage=digitalSignature\nextendedKeyUsage=codeSigning\nauthorityInfoAccess=OCSP;URI:http://ocsp.test.invalid/x\n' > ext
$O x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 20 -extfile ext -out leaf.pem 2>/dev/null
$O pkcs12 -export -inkey leaf.key -in leaf.pem -certfile ca.pem -passout pass:test -out modern.p12
$O pkcs12 -export -legacy -inkey leaf.key -in leaf.pem -certfile ca.pem -passout pass:test -out legacy.p12
CERT=$($O x509 -in leaf.pem -outform DER | $O base64 -A)
profile() {
cat > p.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Name</key><string>Test</string>
<key>ApplicationIdentifierPrefix</key><array><string>TESTTEAM01</string></array>
<key>TeamIdentifier</key><array><string>TESTTEAM01</string></array>
<key>ExpirationDate</key><date>2099-01-01T00:00:00Z</date>
<key>DeveloperCertificates</key><array><data>$CERT</data></array>
<key>ProvisionedDevices</key><array><string>00000000-TEST</string></array>
<key>Entitlements</key><dict>
<key>application-identifier</key><string>TESTTEAM01.$1</string>
<key>com.apple.developer.team-identifier</key><string>TESTTEAM01</string>
<key>get-task-allow</key><false/>
<key>keychain-access-groups</key><array><string>TESTTEAM01.*</string></array>
</dict></dict></plist>
P
$O cms -sign -binary -nodetach -in p.plist -signer leaf.pem -inkey leaf.key -outform DER -out "$2"
}
profile '*' wildcard.mobileprovision
profile 'com.pulsebt.ios' explicit.mobileprovision
rm -f leaf.csr ext p.plist *.key ca.srl
curl -fsSL -o Pulse.ipa https://github.com/pulse-bt/pulse/releases/download/v6.0.0/Pulse-unsigned.ipa
curl -fsSL -o Store.ipa https://github.com/pulse-bt/pulse-store/releases/download/v1.1.0/PulseStore-unsigned.ipa
