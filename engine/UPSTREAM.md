# Motorun kaynağı

Bu klasör [songkeys/cc-same](https://github.com/songkeys/cc-same) (MIT, `LICENSE`) deposunun
`3d5183b` (0.1.12) sürümünden alınan `crates/core` ve `crates/cli` kodudur.

## Bilerek alınmayanlar ve silinenler

Anahtar güvenliği denetiminin sonucu olarak (2026-11-02) şunlar bu kopyada yok:

- `crates/app`: GPUI arayüzü, 508 paket, kendini güncelleyen kod ve tek ağ bağlantısı.
- `notify.rs`: bildirimler. Durum menü çubuğunda görünür.
- `desktop.rs` içinden Claude'u kapatma ve başlatma. Bunu arayüz yapar.
- `service.rs` içinden Windows ve Linux kayıtları ile kopyalanan ajan ikilisi; ajan paketteki aracın kendisidir.

Sonuç: Bu kopyada ağ kodu ve kendini güncelleme yoktur (bilgisayarlar arası eşitlemede bağlantıyı sistemin `git` programı kurar). Mac'te 47 paket
derlenir; hepsi denetimde kaynak commit'leriyle bayt bayt karşılaştırıldı. 47'ncisi `ruzstd`: yalnız Codex'in
sıkıştırılmış oturum dosyalarını açar, derleme betiği ve (seçili özelliklerle) bağımlılığı yoktur.

## Geri alınanlar ve düzeltmeleri (2026-11-03)

Kullanıcı hesap değiştirmeyi ve açılıp kapanan arka plan eşitlemesini istedi. Upstream'den geri alınırken değişenler:

- `logins.rs`:
  - Günlük her taşımadan önce yazılır; upstream önce taşıyıp sonra yazıyordu, araya giren kesinti girişi kayıp bırakıyordu.
  - Sahibi bilinmeyen giriş silinmez; yerine konan, artan ve yarım kalan her şey çöpe gider (30 gün).
  - `bridge-state.json` silinmez, girişle birlikte kenara alınır.
  - `switch` ve `forget` UUID olmayanı reddeder; günlükteki yollar kullanılmadan önce denetlenir.
  - `logins` klasörü her seferinde 700 yapılır, sembolik bağlantıysa reddedilir.
  - Motor Claude'u kapatmaz ve başlatmaz. Claude ya da yardımcısı açıkken reddeder.
- `desktop.rs`: `closed`, `require_closed`, `wait_for_update`. Yalnız ana süreç ve `Claude Helper` süreçleri sayılır: oturumların
  başlattığı öteki programlar giriş dosyalarına dokunmaz, Claude'dan sonra da yaşayabilir.
- `watch.rs`:
  - Yalnız `autoSyncFolders` klasörlerini eşitler, yeni hesabı kendiliğinden doldurmaz.
  - Başka hesapta silinenlere `autoSyncRemovesDeleted` açık değilse dokunmaz.
  - Anlık görüntü en çok saatte bir (elle eşitlemede her seferinde).
  - Ayar dosyası değişince hemen yeni geçiş yapar. Bildirim göstermez; son sorunu kalp atışı dosyasına yazar.
  - Panik süreci bitirir, launchd yeniden başlatır. `--as-agent` ile kayıt dosyası silinince kendisi durur.
- `snapshot.rs`: Kaybolan ya da okunamayan dosya anlık görüntüyü durdurmaz, `skipped` içinde adı geçer; yarım kalan görüntü silinir.
- `export.rs`: Maskeleme JSON dizgesi içindeki `\"password\":\"…\"`, `--password x`, `Authorization: Basic`, `curl -u a:b` ve boşluklu
  parolaları da yakalar.
- Durum klasörü uygulamanınkiyle aynıdır (`~/.local/share/claude-session-sync/engine`): araç elle çalıştırılınca da kilidi ve saklı
  girişleri ortaktır. `--only` artık bir izin listesidir: çalışma sırasında açılan klasör dışarıda kalır.
- `service.rs`: Ajan uygulamadaki aracın kendisini çalıştırır. Disk görüntüsünden ya da geçici kopyadan çalışırken kaydolmaz. Kayıt
  başarısızsa plist dosyası bırakılmaz.
- `accounts.rs`: `find`, `pick`, `Strategy`, `switch`, `add`, `remove` geri geldi; takma ad ve sıra dışı bırakma alınmadı.

## Eklenenler

- `sessions.rs`: seçili oturumları hesaplar arasında kopyalama.
- `terminal.rs`, `transcript.rs`: hiçbir listede olmayan terminal oturumlarını hesaba ekleme.
- `conversation.rs`, `export.rs`: dökümleri okuma; Markdown, HTML, devir dosyası ve ham JSONL olarak yazma,
  anahtar ve parola maskeleme.
- `tools.rs`: Codex ve Gemini oturumlarını okuyup Claude Code dökümüne çevirme. Başka araçların klasörlerine
  yazılmaz, giriş dosyaları okunmaz.
- `--json` çıktıları, `--only` ve `--keep-deleted` seçenekleri: masaüstü uygulaması bunlarla konuşur.
- `--lang tr|en`: dışa aktarılan belgelerin, maskenin ve aktarılan oturumdaki notun dili. Hata adları `code: <ad>` satırıyla verilir.
- `keepDeleted`: başka hesapta silinen oturum, kullanıcı onaylamadan öteki hesaplardan kaldırılmaz.
- `promptAppendSnapshot` ve `toolSurfaceSnapshot` hesaba özel alan sayılır; `rewindEdges` döküm kimliği sayılır.
- Değişiklik yapan her çalıştırmadan önce anlık görüntü alınır (`snapshotEverySeconds: 0`, 50 görüntü saklanır).
- Motor her iş için ayrı süreç olduğundan hesap değişiminden hemen sonra (30 sn) hiçbir klasöre yazılmaz.
- `CC_SAME_FAKE_*` ayarları gerçek Claude klasöründe yok sayılır.

- `seal.rs`, `gitstore.rs`, `hub.rs`: bilgisayarlar arası eşitleme; yeni paket eklemez. Şifreleme ve sıkıştırma Apple'ın
  CommonCrypto ve libcompression kütüphanelerinden, bağlantı sistemin `git` programından. Bilgisayarlar için `HUB_ACCOUNT`
  sahte hesabı planda bir hesap gibi yer alır (`plan.rs`, `apply.rs`, `watch.rs`, `model.rs`).

- 3.2 ile eklenenler, hiçbiri yeni paket ya da ağ kodu getirmez:
  `sqlite.rs` (sistemin `libsqlite3` kütüphanesine FFI), `index.rs`, `center.rs`, `live.rs`, `notes.rs`, `quota.rs` (arama, okuyucu, kullanım);
  `recover.rs`, `repair.rs`, `archive.rs`, `backup_schedule.rs`, `care.rs` (kurtarma, yedek, temizlik);
  `relink.rs`, `handoff.rs`, `mcp.rs`, `workspace.rs` (taşıma, başka araçta sürdürme, salt okunur MCP, çalışma ortamı).

## 4.1'de kırpılanlar (2026-11-14)

Uygulama üç işe indi (aktarma, zip yedeği ve geri yükleme, hesap geçişi); motorda yalnız bunların komutları kaldı:
`logins`, `switch`, `add`, `forget`, `compare`, `copy`, `adopt`, `terminal`, `live`, `updating`,
`recover backup-sessions|backup-restore`, `codex status|accounts|sent|send|threads|take|switch`.

- Kaldırılan modüller: `archive`, `backup_schedule`, `care`, `center`, `codex_sync` (iki yönlü eşitleme),
  `conversation`, `export`, `gitstore`, `handoff`, `hub`, `index`, `mcp`, `merge`, `notes`, `plan`, `quota`,
  `recover`, `relink`, `repair`, `report`, `retention`, `seal`, `service`, `tools`, `usage`, `watch`, `workspace`;
  `sync`, `watch`, `install` ve öteki komutlar; `ruzstd` bağımlılığı.
- Yeni ya da yeniden kurulan: `backup_restore.rs` (yedekten tek oturum geri yükleme; eski `backup_schedule`'dan),
  `codex.rs` (Codex hesapları, Claude'dan Codex'e içe aktarıcıyla, Codex'ten Claude'a dökümle; gidip gelen konuşma
  çoğalmaz), `lang.rs` (metin dili ve sır maskeleme), `terminal::adopt` (dökümü hesaba ekleme).
- Silinen dosyalar çöpte; kırpma öncesinin tam yedeği `~/claude-session-backups/app-v4.0-kirpma-oncesi-*`.

## Upstream'den güncelleme alırken

Otomatik güncelleme yok, bilerek. Yeni bir sürümü almak için farkı okuyun:

```bash
git -C ~/Projects/cc-same fetch origin
git -C ~/Projects/cc-same log --stat 3d5183b..origin/main -- crates/core crates/cli Cargo.lock
```

Kilit dosyası değiştiyse yeni paketlerin de kaynağını denetleyin.

## Derleme ve test

Bağımlılıkların `build.rs` ve proc-macro kodu derlemede çalışır. Bu yüzden derleme ve testler ağsız ve
sahte ev klasörüyle kumlukta çalışır:

```bash
CARGO_HOME=../build/engine-work/cargo-home cargo fetch --locked
scripts/sandboxed.sh ../build/engine-work cargo test --locked --offline --workspace
```
