<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/tr/overview-dark.png">
    <img src="docs/screenshots/tr/overview.png" alt="Her Mac'te aynı oturumlar: MacBook Air, Mac mini ve MacBook Pro tek bir gizli Git reposuna, yedeğinize bağlı. Yalnız yeni mesajlar gönderilir, her oturumun hesaplarını siz seçersiniz, bütün geçmiş reponuzda kalır." width="880">
  </picture>
</p>

<h1 align="center">Claude Git Sync</h1>

<p align="center">
  <b>Claude Code oturumlarınızı Mac'leriniz ve Claude hesaplarınız arasında, size ait gizli bir Git reposuyla eşitler.</b><br>
  Menü çubuğunda duran Mac uygulaması · GitHub, GitLab ya da herhangi bir Git sunucusu · Apple silicon ve Intel · macOS 26 ve üstü
</p>

<p align="center">
  <a href="https://github.com/sefagurel/claude-git-sync/releases/latest"><b>İndir</b></a> ·
  <a href="#başlarken">Başlarken</a> ·
  <a href="#özellikler">Özellikler</a> ·
  <a href="#nasıl-çalışır">Nasıl çalışır</a> ·
  <a href="README.md">English</a>
</p>

Claude Git Sync, Claude Code oturumlarınızı (Claude Desktop uygulamasında ve terminalde yaptığınız konuşmaları)
kullandığınız her Mac'te aynı tutar; her oturumun hangi Claude hesabınızın listesinde görüneceğini de siz seçersiniz.
Her şey size ait gizli bir Git reposu üzerinden gider; böylece repo, konuşma geçmişinizin eksiksiz bir yedeği olur.

<p align="center">
  <img src="docs/screenshots/tr/main.png" alt="Claude Git Sync ana penceresi: her Claude Code oturumu bir satır, her Claude hesabı bir sütun" width="880">
</p>

> **Resmî değildir.** Claude Git Sync bağımsız, açık kaynaklı bir projedir. Anthropic ile bağı yoktur, Anthropic
> tarafından onaylanmamış ve desteklenmemektedir. "Claude", Anthropic'in ticari markasıdır.

## Neden

- Birden fazla Mac'te çalışıyorsunuz ve bir oturuma öteki Mac'te kaldığınız yerden devam etmek istiyorsunuz.
- Birden fazla Claude hesabınız var (örneğin kişisel ve iş) ve aynı oturumu ikisinde de görmek istiyorsunuz.
- Claude Code geçmişinizin, sizin denetiminizdeki bir repoda yedeği olsun istiyorsunuz.

## Öne çıkanlar

- **Yalnız yeni kısım gider.** Bir konuşma uzadıkça yalnız yeni eklenen kısım gönderilir; öteki Mac'ler de yalnız onu
  indirir. Hiçbir şey sıkıştırılmaz ya da yeniden yazılmaz.
- **Her Claude hesabı bir sütun.** Bir oturumu bir hesapta göstermek için kutuyu işaretlersiniz, o hesabın
  listesinden çıkarmak için işareti kaldırırsınız. Konuşmanın kendisi tek kopyadır.
- **Oturum her yerde aynı.** Ad, arşiv durumu, pin ve üst/alt oturum bağları her hesapta ve her Mac'te aynı kalır.
- **Hiçbir mesaj kaybolmaz.** Bir konuşma iki Mac'te ayrı ilerlediyse ikisi de kalır: yeni olan yerinde durur, öteki
  ayrı bir oturum olur.
- **Repo bir yedektir.** Ondan hiçbir şey kendiliğinden silinmez; zorla gönderme (force push) yapılmaz, geçmiş
  yeniden yazılmaz.
- **Eşitlemeden önce bakın.** Bir prova, sonraki eşitlemenin neyi göndereceğini, indireceğini, çatallayacağını ya da
  açacağını satır satır gösterir.
- **Yerel ve gizli.** Menü çubuğu penceresi olan, İngilizce ve Türkçe arayüzlü, açık ve koyu görünümlü bir SwiftUI
  uygulaması. Kullanım verisi toplamaz, hesap istemez: ağa çıkan tek şey, reponuzla konuşan `git` ve GitHub CLI'dır.

## Kurulum

1. DMG'yi [son sürümden](https://github.com/sefagurel/claude-git-sync/releases/latest) indirin.
2. Açın ve **Claude Git Sync**'i **Uygulamalar** klasörüne sürükleyin.
3. Uygulamayı açın. Menü çubuğunda durur, ayrıca bir ana penceresi vardır.

Uygulama bir Developer ID sertifikasıyla imzalanmış ve Apple'ın onayından geçmiştir (notarized); her uygulama gibi
açılır.

Uygulama kendini güncel tutar. Açılınca, Mac uykudan uyanınca ve beş dakikada bir GitHub'da yeni sürüm var mı bakar.
Varsa indirir, aynı geliştiricinin imzasını taşıdığını ve Apple'ın onayından geçtiğini denetler; eşitleme sürmüyorken,
uygulanmayı bekleyen bir değişiklik yokken ve siz pencereyi kullanmıyorken kurar, sonra yeniden açılır. Önceki sürüm
`~/.local/share/claude-git-sync/update/previous/` içinde durur. Kendi derlediğiniz uygulama kendini güncellemez.
Güncellemeyi kendiniz yapmak isterseniz Ayarlar'da **Kendiliğinden güncelle**'yi kapatın.

Ya da [Homebrew](https://brew.sh) ile kurun:

```bash
brew install --cask sefagurel/tap/claude-git-sync
```

Sonrasında uygulama kendini günceller.

### Gerekenler

- macOS 26 ya da üstü, Apple silicon ya da Intel.
- Claude Desktop ve/veya Claude Code.
- `git`: Xcode komut satırı araçlarıyla gelir: `xcode-select --install`.
- GitHub reposu için: giriş yapılmış GitHub CLI: `brew install gh`, ardından `gh auth login`.
- Başka bir Git sunucusu için: HTTPS ile erişim (kimlik bilgileri macOS Anahtar Zinciri'nde) ya da SSH
  (anahtarlarınız `~/.ssh` içinde).

## Başlarken

1. **Repoyu bağlayın.** İlk açılışta tablonun üstündeki şerit bir repo bağlamanızı ister ve **Ayarlar**'ı açar.
   **GitHub reposu** bölümünde **Değiştir…**'e basın; Claude Git Sync'in açtığı repolarınızdan birini seçin, bir adres
   yapıştırın (`kullanıcı/repo`, HTTPS ya da SSH adresi; GitLab ve başka sunucular da olur) ya da GitHub'da yeni bir
   gizli repoyu uygulamaya açtırın. Herkese açık repolar kabul edilmez.
2. **Kontrol et** (⌘R). Uygulama bu Mac'i hiçbir şeyi değiştirmeden repoyla karşılaştırır ve sonraki eşitlemenin ne
   yapacağını gösterir.
3. **Eşitle** (⌘E). İlk eşitleme oturumlarınızı gönderir; sonrakiler yalnız değişenleri gönderir.
4. **Öteki Mac'lerinizde** uygulamayı kurup aynı repoyu bağlayın. Başka yerde başlayan oturumlar ilk eşitlemeden sonra
   görünür.

<p align="center">
  <img src="docs/screenshots/tr/first-run.png" alt="İlk açılış: tablonun üstündeki şerit bir repo bağlamanızı ister" width="49%">
  <img src="docs/screenshots/tr/repo.png" alt="Ayarlar: Claude Git Sync'in açtığı repolarınız ve repo adresi alanı" width="49%">
</p>

## Özellikler

### Oturumlar tablosu

Her oturum bir satır, bu Mac'teki her Claude hesabı onay kutulu bir sütundur. Yeşil nokta, Claude'un şu an açık
olduğu hesabı gösterir.

- Sayılarıyla **Tümü / Aktif / Arşivlenen / Silinen**. Arşivlenen oturumların başında sarı kutu, silinenlerin başında
  kırmızı çöp kutusu durur.
- Alt oturumlar üst oturumlarının altında içeriden başlar; çatalların dal simgesi vardır. Pinli oturumda raptiye durur
  (pin üst oturumdan geliyorsa gri).
- **Mesaj**, **Boyut** ve **Son etkinlik** sütunları ve istenirse **İlk hesap** sütunu (oturumun açıldığı hesap).
  Sıralamak için başlığa tıklayın; genişlik için ayırıcıyı sürükleyin, eski hâline döndürmek için çift tıklayın.
- Oturum adında ya da klasöründe arama.
- Alttaki satır, listede kaç oturum olduğunu, toplam boyutlarını ve her hesapta kaçının açık olduğunu yazar.
- Oturumun ayrıntısını açmak için adına tıklayın. ⌘ ya da ⇧ ile tıklayınca birden çok satır seçilir; ⌘A listedekilerin
  hepsini seçer.

### Oturumun hangi hesaplarda görüneceğini seçin

<p align="center"><img src="docs/screenshots/tr/apply.png" alt="İşaretlenen değişiklikler: yeşil hücreler eklenecek, turuncu hücreler çıkarılacak; Claude'u kapatıp uygula" width="880"></p>

- Bir oturumu (alt oturumlarıyla birlikte) o hesaba eklemek için kutuyu işaretleyin, çıkarmak için işareti kaldırın.
  Değişiklikler önce işaretlenir (yeşil: eklenecek, turuncu: çıkarılacak) ve **Uygula** (⌘↩) ile birlikte yapılır.
  Ardından eşitleme yapılır, öteki Mac'leriniz de aynı olur.
- Bir oturumu bir hesaptan çıkarmak konuşmayı asla silmez. Kaydı saklanır; kutuyu yeniden işaretleyince, hangi Mac'te
  olursa olsun geri gelir.
- Claude, açık olduğu hesabın kayıtlarını bellekte tuttuğu için o hesaptaki değişiklikler yeniden başlatma ister:
  **Claude'u kapatıp uygula** Claude'u kapatır, değişiklikleri uygular ve yeniden açar. Öteki hesaplar Claude açıkken de
  güncellenir.

### Eşitlemeden önce kontrol edin

<p align="center"><img src="docs/screenshots/tr/check.png" alt="Kontrol et'ten sonra: her satırda rozet ve durum çubuğunda özet" width="880"></p>

- **Kontrol et** (⌘R) bu Mac'teki oturumları yeniden okur ve repoya karşı eşitlemenin bir provasını yapar. Hiçbir
  şeyi değiştirmez.
- Her satır bir rozet alır: *burada ileride* (gidecek), *GitHub ileride* (inecek), *iki yönde* (gidip gelecek),
  *çatal olacak*, *klasör açılacak*, *yalnız burada*, *yalnız GitHub'da*, *Claude'da açık*, *çalışıyor* ya da
  *inmeyecek*. Ayrıntı için
  rozetin üstüne gelin, örneğin "+12 mesaj · 4,2 MB inecek".
- Durum çubuğu özeti yazar, örneğin "5 oturum eşitlenmeyi bekliyor · 2 oturum gidecek, 1,4 MB · 2 oturum inecek,
  7,3 MB · 1 çatal oluşacak".
- Başka bir Mac'te başlayıp buraya hiç gelmemiş oturumlar da listelenir; kesikli kutular hangi hesaplarda
  görüneceklerini gösterir.
- Yalnız yeni mesajı olan oturum bekliyor sayılır. Claude'un kendi iç satırları sonraki eşitlemede kendiliğinden gider.

### Eşitleme

<p align="center"><img src="docs/screenshots/tr/syncing.png" alt="Süren eşitleme: aşama, hız, inen ve giden oturumlar, ilerleme çubuğu ve Durdur" width="880"></p>

- **Eşitle** (⌘E) yalnız yeni parçaları gönderir ve yalnız eksik parçaları indirir. Eşitleme sürerken durum çubuğu
  aşamayı, hızı, inen ve giden oturumları ve yüzdeyi gösterir.
- **Durdur** hemen durdurur. O ana kadar inen ve giden her şey kalır; sonraki eşitleme kaldığı yerden sürer.
- Gönderimler en çok 256 MB'lık paketler hâlinde gider; bağlantı koparsa kendiliğinden yeniden denenir.
- Claude'da şu an açık olan oturuma kapanana kadar dokunulmaz: bu Mac'teki yeni mesajları yine gider, gelenler bekler.

### Durum çubuğu ve ayrıntı

<p align="center"><img src="docs/screenshots/tr/details.png" alt="Ayrıntı paneli: durum kartı, uyarılar, Geç ve Giriş yap düğmeli hesaplar, son eşitlemede değişen oturumlar" width="880"></p>

- Alttaki çubuk durumu hep gösterir: güncel, eşitlenmeyi bekliyor, eşitleniyor, durduruldu ya da sorunlarla bitti.
- **Ayrıntı**, tam durumu (son eşitleme, süre, gönderilen, inen, repoya son gönderen Mac), uyarıları, hesaplarınızı
  ve son eşitlemede değişen oturumları gösteren bir panel açar.
- **Geç**, Claude'u kapatıp öteki hesapla yeniden açar. **Giriş yap**, girişi bu Mac'te saklı olmayan bir hesap için
  Claude'un giriş sayfasını açar.
- Uyarılar şunları söyler: bir konuşma çatallandıysa; gelen oturumların görünmesi için Claude'un yeniden başlaması
  gerekiyorsa (**Claude'u yeniden başlat**; uyarı Claude gerçekten yeniden başlayana kadar kalır); açık oturumlar
  kapanınca eşitlenecekse.
- Başka bir Mac'in gönderdiği ve bu Mac'e henüz inmemiş değişiklik varsa çubuk bunu yazar:

<p align="center"><img src="docs/screenshots/tr/github-ahead.png" alt="Durum çubuğu: GitHub'da inmemiş değişiklik var" width="880"></p>

### Filtreleme, sıralama ve gruplama

<p align="center">
  <img src="docs/screenshots/tr/filter.png" alt="Filtrele paneli" width="49%">
  <img src="docs/screenshots/tr/grouped.png" alt="İki filtreyle klasöre göre gruplanmış oturumlar" width="49%">
</p>

- **Filtrele** tek bir panel açar: **Göster** (Tümü / Değişecekler / Farkı olanlar), **Sırala** (son etkinlik,
  oluşturulma, boyut, mesaj, ad, klasör, ilk hesap), **Yön**, **Grupla** (klasör, ilk hesap, ilk Mac, son Mac, ay),
  ilk hesap, ilk Mac, son kullanıldığı Mac, son etkinlik, pin, arşiv ve silinme filtreleri, ve **Sütunlar**.
- Seçtiğiniz filtreler tablonun üstünde silinebilir çipler olarak görünür.
- Grup başlıkları oturum sayısını, toplam boyutu ve her hesapta kaç oturumun açık olduğunu yazar.

### Hesap sütunu menüsü

<p align="center"><img src="docs/screenshots/tr/account-menu.png" alt="Bir hesabın sütun başlığındaki menü" width="880"></p>

Bir hesabın sütun başlığına tıklayınca: listedeki bütün oturumları o hesaba ekleyebilir, yalnız o hesapta açık olanları
(ya da olmayanları) gösterebilir ya da sütunu vurgulayabilirsiniz. Bir hesaptaki her şeyi başka bir hesaba kopyalamak
için önce ilk hesapta açık olanları gösterin, sonra ikinci hesabın menüsünden **Listedeki … oturumun hepsini aç**'ı
seçin (menüde listedeki oturum sayısıyla yazar).

### Arşivleme, taşıma ve silme

<p align="center">
  <img src="docs/screenshots/tr/row-menu.png" alt="Bir oturumun sağ tık menüsü" width="49%">
  <img src="docs/screenshots/tr/deleted-menu.png" alt="Silinmiş bir oturumun sağ tık menüsü: Diskten sil ve Her yerden sil" width="49%">
</p>

- Bir satıra sağ tıklayın ya da birkaçını seçip sağ tıklayın: **Ayrıntıları göster**, **Aktif'e gönder**,
  **Arşivlenen'e gönder**, **Silinen'e gönder**. Alt oturumlar üst oturumlarıyla birlikte gider; taşımalar Uygula'ya
  basınca yazılır.
- Arşivleme, bu Mac'teki her hesaba Claude'un kendisi gibi yazılır ve sonraki eşitlemeyle öteki Mac'lere ulaşır. Hangi
  hesapta ya da Mac'te yapılmış olursa olsun son değişiklik geçerlidir.
- Bir oturum, her hesaptan çıkarılınca *silinmiş* olur. Silinmiş oturumlarda her biri ayrıca onay isteyen iki işlem
  daha vardır:
  - **Diskten sil…** konuşma dosyalarını bütün Mac'lerinizden siler, repoda tutar. Oturumu bir hesaba yeniden
    eklemek dosyaları geri getirir.
  - **Her yerden sil…** dosyaları ve kayıtları bütün Mac'lerinizden ve reponun son hâlinden siler. Eski commit'lerde
    durmaya devam ederler, çünkü geçmiş yeniden yazılmaz. Oturumun bütün mesajlarını içeren başka bir oturum yoksa onay
    penceresi sizi uyarır.
- Bu Mac'te silinen dosyalar macOS Çöp Sepeti'ne gider.
- Aynı menüdeki **Bunu eşitleme**, oturumu alt oturumlarıyla birlikte bu Mac'te tutar: yeni mesajları ne gider ne iner.
  **Klasörünü eşitleme** aynısını bütün bir klasör için yapar; orada sonradan açacağınız ve terminalde başlattığınız
  oturumlar da buna girer. Repoda olan yerinde kalır; **Yeniden eşitle** kaldığı yerden sürdürür. Bu seçim yalnız bu
  Mac içindir, ötekilere gönderilmez.

<p align="center"><img src="docs/screenshots/tr/delete-everywhere.png" alt="Her yerden sil onayı" width="880"></p>

### Oturum ayrıntısı

<p align="center"><img src="docs/screenshots/tr/session-details.png" alt="Oturum ayrıntısı: genel bilgiler, context doluluğu, alt oturumlar, dökümler, işaretler ve hesaplar" width="880"></p>

- **Genel:** klasör, oluşturulma zamanı ve oturumun açıldığı yer (hesap ve Mac), son etkinlik ve en son kullanıldığı
  Mac, boyut ve mesaj sayısı, **context doluluğu** (son yanıtın token sayısının modelin sınırına oranı ve kaç kez
  sıkıştırıldığı), eşitleme durumu, üst ve alt oturumlar (şimdiki ve eskileri), oturum kimliği ve dökümleri (burada ve
  repodaki boyutlarıyla).
- **İşaretler:** ad ve kimin verdiği, önceki adlar, pin, arşiv, tür, pull request'ler ve başkaları.
- **Hesaplar:** oturumun kaydı olan her hesap için durum, model, effort, izin kipi, son bakış, son etkinlik, mesaj,
  bağlayıcılar ve kuruluş.

### Geri sarılan mesajı her yerden silin

<p align="center">
  <img src="docs/screenshots/tr/rewinds.png" alt="Oturum ayrıntısındaki Geri sarmalar kartı" width="49%">
  <img src="docs/screenshots/tr/rewind-delete.png" alt="Geri sarılan mesajı her yerden silme onayı" width="49%">
</p>

Claude'da geri sardığınızda geri aldığınız mesaj konuşmadan çıkar, ama eski döküm dosyasında kalır ve o dosya da öteki
dosyalar gibi eşitlenir. Mesajda tutmak istemediğiniz bir şey varsa (örneğin bir parola), **Geri sarmalar** kartındaki
**Her yerden sil…** onu ve ona verilen yanıtları bu Mac'ten, reponun şimdiki hâlinden ve eşitlediklerinde öteki
Mac'lerinizden siler. Şimdiki konuşmanız değişmez. Eski commit'lerde ve Claude'un kendi istem geçmişinde durmaya devam
eder; o parolayı da değiştirin.

### Ayarlar

<p align="center"><img src="docs/screenshots/tr/settings.png" alt="Ayarlar: dil, görünüm, repo, hesaplar, Mac'ler ve sorun giderme" width="880"></p>

- **Genel:** dil (English ya da Türkçe) ve görünüm (Sistem, Açık, Koyu). **Kendiliğinden eşitle** (başta kapalı), bir
  Claude oturumu kapandıktan ve Mac uyandıktan kısa süre sonra eşitler; uygulanmayı bekleyen değişiklik varsa bekler.
  **Kendiliğinden güncelle** kapatılabilir. **Girişte aç**, Mac'e giriş yaptığınızda uygulamayı pencere açmadan menü
  çubuğunda başlatır.
- **Repo:** bağlı repo; gizliyse kilit simgesiyle. **Değiştir…** Claude Git Sync'in açtığı repolarınızı listeler ve
  her adresi kabul eder.
- **Hesaplar:** bir hesabı tablodan, filtrelerden ve menülerden gizleyin. Hiçbir şey silinmez, eşitlenmeye devam eder.
- **Mac'ler:** her Mac'in son eşitlediği uygulama sürümü.
- **Sorun giderme:** günlükler (her eşitlemenin her adımı, 14 gün tutulur) ve güvenlik kopyaları (eşitlemenin yerine
  yenisini koyduğu dosyalar ve Claude'un oturum kayıtlarının değişmeden önceki anlık görüntüleri). **Eskileri sil…**
  30 günden eski kaç kopya olduğunu gösterir, onaylarsanız siler.

### Menü çubuğu

<p align="center"><img src="docs/screenshots/tr/menu-bar.png" alt="macOS menü çubuğundaki Claude Git Sync simgesinden açılan menü penceresi" width="760"></p>

Durum, hesaplarınız ve uyarılar bir tık uzakta; **Kontrol et** ve **Eşitle** de burada. Simge eşitlerken dolar,
ilgilenmeniz gereken bir şey olduğunda içinde ünlem çıkar.

### Koyu görünüm

<p align="center"><img src="docs/screenshots/tr/dark.png" alt="Koyu görünümde ana pencere" width="880"></p>

### Klavye kısayolları

| Tuş | İşlem |
| --- | --- |
| ⌘R | Kontrol et |
| ⌘E | Eşitle |
| ⌘↩ | İşaretlenen değişiklikleri uygula |
| ⌘A | Listedeki bütün oturumları seç |
| Esc | Paneli kapat, işaretlenen değişikliklerden vazgeç ya da ayrıntı sayfasından geri dön |

## Nasıl çalışır

### Ne eşitlenir

- `~/.claude/projects/<proje>/<oturum>.jsonl` ve oturumun klasörü (alt ajanlar, araç çıktıları).
- `~/.claude/file-history/<oturum>/` (Claude'un dosyaları geri getirmek için kullandığı geri alma noktaları).
- Claude Desktop'ın oturum kayıtları:
  `~/Library/Application Support/Claude/claude-code-sessions/<hesap>/<kuruluş>/local_*.json`.

Eşitlenmeyenler: `memory` klasörleri, Cowork oturumları, Claude'un ayarları ve ilgisiz dosyaları gösteren kısayollar
(symlink). Hiçbir hesabın listesinde olmayan oturumlar (örneğin betiklerin başlattıkları) yine eşitlenir, yalnız
tabloda görünmezler.

### Repodaki düzen

Her dosya, numaralı parçalardan oluşan bir klasör olur:

```
projects/_home-Projects-storefront/<oturum>.jsonl/000000-16777216-MacBook-Air
projects/_home-Projects-storefront/<oturum>.jsonl/000001-16777216-MacBook-Air
projects/_home-Projects-storefront/<oturum>.jsonl/000002-734003-Mac-mini
```

- Parçanın adı: sıra numarası, bayt cinsinden boyu ve onu ekleyen Mac.
- Parçalar hiç sıkıştırılmaz ve değiştirilmez, 16 MB'ı geçmez (GitHub 100 MB'tan büyük dosyayı reddeder).
- `cat "<dosya>"/* > geri.jsonl` her dosyayı yeniden oluşturur.
- `_home` her Mac'in kendi ev klasörü demektir; böylece Mac'lerdeki kullanıcı adlarının farklı olması sorun olmaz.
  Oturum kayıtlarındaki yollar `${HOME}` olarak saklanır ve her Mac'te çevrilir.
- Bir oturum kaydı iki parça olarak saklanır: her hesapta ve Mac'te ortak alanlar (ad, arşiv, üst oturum, model, klasör
  ve benzerleri) ve geri kalanın Mac ve hesap başına yedeği (`desktop/marks/…`).
- Pinlerin, pin sırasının, kökenlerin (oturumun açıldığı hesap ve Mac) ve "hesaptan çıkarıldı" işaretlerinin kendi
  küçük dosyaları vardır.

### Eşitleme nasıl karar verir

| Durum | Yapılan |
| --- | --- |
| Bu Mac'teki dosya repodakinin devamı | Yalnız yeni kısım gönderilir |
| Repodaki dosya bu Mac'tekinin devamı | Yalnız eksik parçalar indirilip sona eklenir |
| İki tarafta da yeni mesaj var | Çatal: yeni olan konuşma yerinde kalır, öteki ayrı oturum olur |
| Yalnız Claude'un iç satırları farklı | Mesajı olan taraf geçer; çatal açılmaz |
| Oturum Claude'da çalışıyor | Gelen değişiklikler bekler; bu Mac'teki yeni mesajlar yine gider |
| Dosya bu Mac'te silinmiş | Geri indirilmez; repoda ve öteki Mac'lerde durur |
| İki Mac bir kaydın farklı alanlarını değiştirmiş | İki değişiklik de kalır |

### Güvenlik

- Bir şey gönderilmeden önce yeni mesaj ve dosyalarda bilinen servislerin erişim anahtarları (GitHub, GitLab, Anthropic,
  OpenAI, Stripe, AWS, Slack, npm) ve özel anahtarlar aranır. İçinde bunlardan biri olan oturum, siz **Yine de gönder**'e
  basana kadar bu Mac'te kalır; ötekiler her zamanki gibi eşitlenir. Bu, bilinen biçimleri yakalar, her parolayı değil.
- Herkese açık repolar kabul edilmez. GitHub'da reponun gizli olduğuna bakılır; başka sunucularda reponun giriş
  yapmadan okunamadığına bakılır. SSH adresinde aynı sunucuya HTTPS üzerinden sorulur; sunucu orada yanıt vermezse
  uygulama bunu bilemez, reponun gizli olduğundan siz emin olun.
- Repo bir yedektir: her eşitleme yeni bir commit ekler, zorla gönderme yapılmaz ve ondan hiçbir şey kendiliğinden
  silinmez. Tek istisna, sizin onayladığınız **Her yerden sil…**'dir; o da veriyi yalnız son hâlden kaldırır,
  geçmişten değil.
- Uygulama oturum kayıtlarını değiştirmeden önce anlık görüntülerini alır; yerine yenisini koyduğu dosyalar bir çöp
  klasörüne gider. İkisi de `~/.local/share/claude-git-sync/` içindedir ve Ayarlar'dan açılır. Kendiliğinden hiç
  silinmezler; yalnız siz Ayarlar'dan isterseniz silinirler.
- Uygulama Claude'un ayar dosyasına hiçbir zaman yazmaz; yalnız okur.
- Başka bir Mac'te başlayan bir oturumun proje klasörü burada yoksa klasör boş olarak açılır; böylece Claude size klasör
  seçtirmek yerine oturumu açar.
- Uygulama yalnız `main` dalını kullanır ve kendisinin açmadığı dosyalar bulunan bir repoya yazmaz.

### Başka Git sunucuları

- Her HTTPS ya da SSH adresi olur: `https://git.example.com/grup/repo.git`, `git@git.example.com:grup/repo.git`,
  `ssh://git@git.example.com:2222/grup/repo.git`.
- Önce sunucuda boş ve gizli bir repo açın; repo oluşturma ve listeleme yalnız GitHub'da çalışır.
- Sunucu parçalı çekmeyi (`uploadpack.allowFilter`) ve nesneyi kimliğiyle istemeyi (`uploadpack.allowAnySHA1InWant`
  ya da Git protokolünün 2. sürümü) desteklemelidir. GitHub destekler. GitLab'ın da desteklemesi beklenir, ama gerçek
  bir GitLab'da henüz denenmedi.

## Komut satırı

Uygulamanın betikler ve sorun giderme için bir komut satırı kipi vardır:

```bash
"/Applications/Claude Git Sync.app/Contents/MacOS/ClaudeGitSync" --cli status
```

| Komut | Ne yapar |
| --- | --- |
| `sync` | Bağlı repoyla eşitler |
| `status` | Hiçbir şeyi değiştirmeden ne gönderilip ne indirileceğini gösterir |
| `preview` | Sonraki eşitlemenin her oturumda neyi değiştireceğini gösterir |
| `look` | Repoda bu Mac'e inmemiş değişiklik var mı bakar (çıkış kodu 0: aynı, 1: yeni değişiklik var, 2: bakılamadı) |
| `last`, `log` | Son eşitlemenin özeti; günlüğün son satırları |
| `accounts`, `sessions` | Bu Mac'teki Claude hesapları; oturumlar ve onları listeleyen hesaplar |
| `assign <oturum> <hesap> on\|off` | Oturumu (alt oturumlarıyla) bir hesabın listesine ekler ya da listesinden çıkarır |
| `archive <oturum> on\|off`, `move active\|archived\|deleted <oturum>…` | Oturumları arşivler ya da taşır |
| `purge <oturum> disk\|all` | Oturumun dosyalarını Mac'lerinizden ya da her yerden siler |
| `rewinds <oturum>`, `cut <oturum> <geri-sarma>` | Oturumun geri sarmalarını listeler; geri sarılan mesajı her yerden siler |
| `repos`, `inspect <repo>`, `set-remote <repo>`, `create-repo <repo>` | Repoları listeler, inceler, bağlar ya da oluşturur |
| `update [install]` | GitHub'da yeni sürüm var mı bakar; varsa indirip imzasını denetler (`install`: uygulamanın yerine de kurar) |

Komut satırı uygulamada seçili dilde yazar; tek bir komutun dilini değiştirmek için başına `CGS_LANG=en` ya da
`CGS_LANG=tr` ekleyin.

## Kaynaktan derleme

Xcode 26 ya da üstü gerekir (yalnız komut satırı araçları kullanılır; Xcode projesi yoktur).

```bash
git clone https://github.com/sefagurel/claude-git-sync.git
cd claude-git-sync
./build.sh
```

Uygulama `build/Claude Git Sync.app` olarak, Apple silicon ve Intel için birlikte derlenir.

- `scripts/dev_build.sh` `build/dev/` içine hızlı bir hata ayıklama derlemesi yapar.
- `scripts/release.sh` uygulamayı derler ve bütün deneme setlerini aynı anda çalıştırır; `scripts/release.sh dmg`
  ayrıca DMG oluşturur.
- `scripts/notarize.sh` uygulamayı Developer ID sertifikasıyla imzalar, Apple'ın onayından geçirir ve imzalı bir DMG
  oluşturur.
- **Geç** ve **Giriş yap** düğmeleri `engine/` klasöründeki hesap motorunu kullanır; bu, Rust ile yazılmış
  [cc-same](https://github.com/songkeys/cc-same)'in değiştirilmiş bir derlemesidir. `scripts/build_engine.sh` onu iki
  işlemci türü için `build/engine/cc-same` olarak derler ([Rust](https://rustup.rs) gerekir); `build.sh` motoru oradan
  ya da `CC_SAME` değişkeninin gösterdiği yerden pakete koyar. O olmadan bu iki düğme motorun bulunamadığını söyler;
  geri kalan her şey çalışır.

### Sürümler

`main` dalına giren her birleştirme ve her pull request GitHub'da derlenip denenir (`.github/workflows/release.yml`).
Bakımcı çalışmayı onaylayınca uygulama Developer ID sertifikasıyla imzalanır, Apple'ın onayından geçer ve yeni bir
sürüm olarak yayınlanır (`v0.1.1`, `v0.1.2`, …); Homebrew tarifi de aynı anda güncellenir. İmza anahtarları yalnız
`main` dalında çalışan ve bu onayı bekleyen korumalı bir `release` ortamında durur.
`scripts/setup_release_keys.sh` onları tek seferde oraya koyar: sertifikayı anahtar zincirinden dışa aktarır, App Store
Connect API anahtarının indirilmesini bekler, Homebrew deposu için bir deploy key oluşturur ve hepsini o ortamın sırları
olarak saklar. Kurulu uygulamalar yeni sürümü birkaç dakika içinde kendiliğinden alır.

### Denemeler

- `python3 -I scripts/trials/two_macs.py <boş klasör>`: dört sahte Mac ve yerel bir repo, 393 denetim.
- `python3 -I scripts/trials/edge_cases.py <boş klasör>`: aynı anda çalışan 60 uç durum, 1.522 denetim.
- `python3 -I scripts/trials/other_host.py <boş klasör>`: gerçek HTTP Git üzerinden GitHub dışı sunucular, 67 denetim.
- `scripts/trials/pencere/`: pencereyi ekran dışında çizer ve görüntü alır; bu README'deki görüntüler oradan gelir.

Belirli bir derlemeyi denemek için `CGS_BINARY` değişkenine uygulamanın dosyasını verin (`scripts/release.sh` bunu
kendisi yapar).

## Bilinen sınırlar

- Claude Git Sync, Claude Desktop'ın ve Claude Code'un kendi iç dosyalarını okur ve yazar. Bunlar herkese açık bir
  arayüz değildir; bir Claude güncellemesi onları değiştirebilir. Reponuz her sürümü saklar, ama uygulamayı bunu
  bilerek kullanın.
- Uygulama aynı anda tek repoyla çalışır.
- Claude'un açık olduğu hesaba yazmak ve hesap değiştirmek, Claude'un kapatılıp yeniden açılmasını gerektirir;
  istediğinizde uygulama bunu sizin yerinize yapar.
- Başka Git sunucuları gerçek bir GitLab'da henüz denenmedi.

## Teşekkür

Hesap değiştirme, Songkeys'in MIT lisanslı [cc-same](https://github.com/songkeys/cc-same) projesini kullanır.
Uygulama onun değiştirilmiş bir derlemesini içerir; kaynağı `engine/` klasöründedir (değişiklikler
`engine/UPSTREAM.md` içinde) ve lisansı uygulamanın içinde bulunur.

## Lisans

Claude Git Sync [MIT Lisansı](LICENSE) ile yayınlanır.
