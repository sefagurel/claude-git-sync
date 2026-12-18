#!/bin/zsh
set -euo pipefail
setopt null_glob
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="sefagurel/claude-git-sync"
TAP="sefagurel/homebrew-tap"
ENVIRONMENT="release"
DEPLOY_KEY_TITLE="claude-git-sync release"
DOWNLOADS="${CGS_DOWNLOADS:-$HOME/Downloads}"
STEPS=(${=CGS_STEPS:-cert notary tap finish})
IDENTITY="${CGS_IDENTITY:-$(sed -nE "s/^ *SIGN_IDENTITY: '(.*)'\$/\1/p" "$ROOT/.github/workflows/release.yml")}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/claude-git-sync-keys.XXXXXX")"
chmod 700 "$WORK"
TEST_KEYCHAIN="$WORK/test.keychain-db"
cleanup() {
  [ -f "$TEST_KEYCHAIN" ] && security delete-keychain "$TEST_KEYCHAIN" 2>/dev/null
  rm -rf "${WORK:?}"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

title() { print -P "\n%B$1%b" }
fail() { print -r -- $'\e[31m'"$1"$'\e[0m' >&2; exit 1 }
yes_no() {
  local answer
  while true; do
    read -r "answer?$1 [e/h] " || exit 1
    case "${answer:l}" in
      e|evet|y|yes) return 0 ;;
      h|hayır|hayir|n|no) return 1 ;;
    esac
  done
}
put_secret() {
  if [ -n "${CGS_DRY_RUN:-}" ]; then
    print "  (deneme) $1: $(wc -c | tr -d ' ') bayt gönderilecekti"
  else
    gh secret set "$1" --env "$ENVIRONMENT" -R "$REPO" > /dev/null
    print "  ✓ $1 GitHub'a kondu"
  fi
}
wants() { (( ${STEPS[(Ie)$1]} )) }

title "Claude Git Sync: imzalı sürüm anahtarları"
print "Bu betik anahtarları GitHub'daki '$ENVIRONMENT' ortamına koyar. Değerler ekrana yazılmaz."
command -v gh > /dev/null || fail "gh bulunamadı (brew install gh)."
gh auth status -h github.com > /dev/null 2>&1 || fail "GitHub'a giriş yapılmamış: gh auth login"
gh api "repos/$REPO/environments/$ENVIRONMENT" --jq .name > /dev/null 2>&1 || fail "$REPO deposunda '$ENVIRONMENT' ortamı bulunamadı."
[ -n "$IDENTITY" ] || fail "İş akışında SIGN_IDENTITY bulunamadı."

if wants cert; then
  title "1/3 Developer ID sertifikası"
  cat > "$WORK/export.swift" <<'SWIFT'
import Foundation
import Security

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

func expiry(_ certificate: SecCertificate) -> Double {
    let key = kSecOIDX509V1ValidityNotAfter as String
    guard let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1ValidityNotAfter] as CFArray, nil) as? [String: Any],
          let entry = values[key] as? [String: Any],
          let value = entry[kSecPropertyKeyValue as String] as? NSNumber else { return 0 }
    return value.doubleValue
}

let arguments = CommandLine.arguments
guard arguments.count == 3, ["check", "export"].contains(arguments[1]) else { fail("usage: check|export <name>") }
let name = arguments[2]
var found: CFTypeRef?
var query: [String: Any] = [kSecClass as String: kSecClassIdentity, kSecReturnRef as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
if let path = ProcessInfo.processInfo.environment["CGS_KEYCHAIN"] {
    var keychain: SecKeychain?
    guard SecKeychainOpen(path, &keychain) == errSecSuccess, let keychain else { fail("Anahtar zinciri açılamadı: \(path)") }
    query[kSecMatchSearchList as String] = [keychain]
}
let status = SecItemCopyMatching(query as CFDictionary, &found)
guard status == errSecSuccess, let identities = found as? [SecIdentity] else { fail("Anahtar zincirinde imza kimliği yok (\(status))") }
let now = Date().timeIntervalSinceReferenceDate
let matches = identities.compactMap { identity -> (SecIdentity, Double)? in
    var certificate: SecCertificate?
    guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
          SecCertificateCopySubjectSummary(certificate) as String? == name else { return nil }
    return (identity, expiry(certificate))
}.filter { $0.1 > now }.sorted { $0.1 > $1.1 }
guard let chosen = matches.first?.0 else { fail("Geçerli \"\(name)\" sertifikası anahtar zincirinde bulunamadı") }
if arguments[1] == "check" {
    print("ok")
    exit(0)
}
guard let passphrase = ProcessInfo.processInfo.environment["P12_PASSPHRASE"], !passphrase.isEmpty else { fail("P12_PASSPHRASE eksik") }
var parameters = SecItemImportExportKeyParameters()
parameters.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
parameters.passphrase = Unmanaged.passRetained(passphrase as CFString)
var exported: CFData?
let result = SecItemExport(chosen, .formatPKCS12, [], &parameters, &exported)
guard result == errSecSuccess, let data = exported as Data? else {
    fail("Dışa aktarılamadı (\(result)): \(SecCopyErrorMessageString(result, nil) as String? ?? "")")
}
FileHandle.standardOutput.write(data)
SWIFT
  print "Hazırlanıyor…"
  xcrun swiftc -O -swift-version 5 -o "$WORK/Claude Git Sync anahtar kurulumu" "$WORK/export.swift" 2> "$WORK/swiftc.log" || { cat "$WORK/swiftc.log" >&2; fail "Yardımcı derlenemedi."; }
  EXPORTER="$WORK/Claude Git Sync anahtar kurulumu"
  "$EXPORTER" check "$IDENTITY" > /dev/null || fail "Sertifika yok ya da süresi dolmuş: $IDENTITY"
  print "Bulundu: $IDENTITY"
  print "Şimdi macOS bir pencere açıp anahtarın dışa aktarılması için Mac'inizin giriş parolasını soracak."
  print "Parolayı girip 'Allow' deyin."
  PASSPHRASE="$(openssl rand -hex 24)"
  P12_PASSPHRASE="$PASSPHRASE" "$EXPORTER" export "$IDENTITY" > "$WORK/identity.p12" || fail "Sertifika dışa aktarılamadı (pencerede 'Deny' denmiş olabilir). Betiği yeniden çalıştırın."
  security create-keychain -p deneme "$TEST_KEYCHAIN"
  security import "$WORK/identity.p12" -k "$TEST_KEYCHAIN" -P "$PASSPHRASE" > /dev/null
  security find-identity -p codesigning "$TEST_KEYCHAIN" | grep -qF "\"$IDENTITY\"" || fail "Dışa aktarılan dosyada imza kimliği görünmedi."
  security delete-keychain "$TEST_KEYCHAIN"
  print "  ✓ Dışa aktarılan dosya denendi: sertifika ve anahtarı içinde"
  base64 -i "$WORK/identity.p12" | put_secret DEVELOPER_ID_P12
  printf '%s' "$PASSPHRASE" | put_secret DEVELOPER_ID_P12_PASSWORD
  rm -f "$WORK/identity.p12"
fi

if wants notary; then
  title "2/3 Apple onayı (notarization) için App Store Connect anahtarı"
  before=("$DOWNLOADS"/AuthKey_*.p8(N.))
  newest=("$DOWNLOADS"/AuthKey_*.p8(N.om))
  P8=""
  if (( ${#newest} )) && yes_no "İndirilenler'de daha önce indirilmiş ${newest[1]:t} var. Onu kullanayım mı?"; then
    P8="${newest[1]}"
  fi
  if [ -z "$P8" ]; then
    if [ -n "${CGS_DRY_RUN:-}" ]; then print "  (deneme) tarayıcıda App Store Connect açılacaktı"; else open "https://appstoreconnect.apple.com/access/integrations/api"; fi
    print "Tarayıcıda App Store Connect açıldı (Users and Access → Integrations → App Store Connect API):"
    print "  1) 'Team Keys' sekmesinde '+' düğmesine basın (ilk kez ise önce 'Request Access')."
    print "  2) Name: GitHub notarization · Access: Developer → 'Generate'."
    print "  3) Yeni satırdaki 'Download' ile anahtarı indirin."
    print "Dosya İndirilenler'e düşünce kendiliğinden devam edeceğim. macOS İndirilenler için izin sorarsa 'Allow' deyin."
    print "(Başka bir yere kaydettiyseniz dosyayı bu pencereye sürükleyip Enter'a basın.)"
    while [ -z "$P8" ]; do
      for file in "$DOWNLOADS"/AuthKey_*.p8(N.); do
        (( ${before[(Ie)$file]} )) || { P8="$file"; break; }
      done
      [ -n "$P8" ] && break
      line=""
      if read -t 2 -r line; then
        line="${line%"${line##*[![:space:]]}"}"
        line="${(Q)line}"
        if [ -f "$line" ]; then P8="$line"; else print "Dosya bulunamadı: $line"; fi
      fi
    done
  fi
  [[ "${P8:t}" =~ '^AuthKey_([A-Za-z0-9]+)' ]] || fail "Dosya adından anahtar kimliği okunamadı: ${P8:t}"
  KEY_ID="${match[1]}"
  print "Anahtar: ${P8:t} (Key ID: $KEY_ID)"
  while true; do
    read -r "ISSUER?Sayfanın üstündeki 'Issuer ID' değerini kopyalayıp buraya yapıştırın: " || exit 1
    ISSUER="${ISSUER//[[:space:]]/}"
    if [[ ! "$ISSUER" =~ '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$' ]]; then
      print "Bu bir Issuer ID'ye benzemiyor (biçimi: 12345678-abcd-1234-abcd-123456789abc)."
      continue
    fi
    print "Apple'a soruluyor…"
    if xcrun notarytool history --key "$P8" --key-id "$KEY_ID" --issuer "$ISSUER" --output-format json > /dev/null 2> "$WORK/notary.log"; then
      print "  ✓ Apple anahtarı kabul etti"
      break
    fi
    print -r -- $'\e[31m'"Apple kabul etmedi:"$'\e[0m'" $(tail -1 "$WORK/notary.log")"
    yes_no "Issuer ID'yi yeniden girip tekrar deneyeyim mi?" || fail "Anahtar doğrulanamadı; GitHub'a konmadı."
  done
  base64 -i "$P8" | put_secret NOTARY_KEY
  printf '%s' "$KEY_ID" | put_secret NOTARY_KEY_ID
  printf '%s' "$ISSUER" | put_secret NOTARY_ISSUER
  if [ -z "${CGS_DRY_RUN:-}" ] && yes_no "${P8:t} artık GitHub'da. Bu Mac'teki kopyası kalıcı olarak silinsin mi? (geri alınamaz)"; then
    rm -f "$P8"
    print "  ✓ Silindi"
  fi
fi

if wants tap; then
  title "3/3 Homebrew tarifini güncelleyecek anahtar"
  ssh-keygen -q -t ed25519 -N "" -C "$DEPLOY_KEY_TITLE" -f "$WORK/tap_key"
  gh api meta --jq '.ssh_keys[] | "github.com " + .' > "$WORK/known_hosts"
  SSH_COMMAND="ssh -i $WORK/tap_key -o IdentitiesOnly=yes -o UserKnownHostsFile=$WORK/known_hosts -o BatchMode=yes"
  if [ -n "${CGS_DRY_RUN:-}" ]; then
    print "  (deneme) $TAP deposuna yazma izinli deploy key eklenecekti"
  else
    for old in $(gh api "repos/$TAP/keys" --jq ".[] | select(.title == \"$DEPLOY_KEY_TITLE\") | .id"); do
      gh api -X DELETE "repos/$TAP/keys/$old" > /dev/null
    done
    gh api "repos/$TAP/keys" -f title="$DEPLOY_KEY_TITLE" -f key="$(cat "$WORK/tap_key.pub")" -F read_only=false > /dev/null
    for attempt in 1 2 3 4 5; do
      GIT_SSH_COMMAND="$SSH_COMMAND" git clone -q --depth 1 "git@github.com:$TAP.git" "$WORK/tap" 2> "$WORK/clone.log" && break
      [ $attempt = 5 ] && { cat "$WORK/clone.log" >&2; fail "Yeni anahtarla $TAP okunamadı."; }
      sleep 3
    done
    (cd "$WORK/tap" && GIT_SSH_COMMAND="$SSH_COMMAND" git push --dry-run -q origin HEAD:main) 2> "$WORK/push.log" || { cat "$WORK/push.log" >&2; fail "Yeni anahtar $TAP deposuna yazamıyor."; }
    print "  ✓ $TAP deposuna yazabilen anahtar eklendi ve denendi"
  fi
  put_secret HOMEBREW_TAP_DEPLOY_KEY < "$WORK/tap_key"
  rm -f "$WORK/tap_key"
fi

if wants finish; then
  title "Bitti"
  if [ -n "${CGS_DRY_RUN:-}" ]; then
    print "  (deneme) RELEASES_ENABLED=true yapılacaktı"
  else
    gh variable set RELEASES_ENABLED --body true -R "$REPO" > /dev/null
    print "  ✓ İmzalı sürüm işi açıldı"
    print "GitHub'daki anahtarlar:"
    gh secret list --env "$ENVIRONMENT" -R "$REPO" | sed 's/^/  /'
    if yes_no "İlk imzalı sürümü şimdi başlatayım mı?"; then
      gh workflow run release.yml -R "$REPO" --ref main
      print "Başladı. Derleme ve denemeler yaklaşık 9 dakika sürer; sonra GitHub onayınızı ister (e-posta ve bildirim):"
      print "'Review deployments' → 'release' kutusu → 'Approve and deploy'. Onaydan sonra imzalanıp yayınlanır."
      sleep 3
      open "https://github.com/$REPO/actions/workflows/release.yml"
    fi
  fi
fi
