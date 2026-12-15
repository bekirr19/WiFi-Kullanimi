# Wi-Fi Kullanımı — kurulum talimatı (Claude için)

Bu klasör, macOS için bir menü çubuğu uygulamasının kaynak kodudur: Mac'in Wi-Fi
üzerinden ne kadar internet kullandığını, uygulama ve sunucu bazında gösterir.
Kullanıcı "kur" dediğinde aşağıdaki adımları izle. Kullanıcı istemedikçe kodu
değiştirme; yalnızca derle ve kur. Kullanıcıyla Türkçe konuş.

## Gereksinimler

- macOS 14 (Sonoma) veya üstü. Kontrol: `sw_vers -productVersion`
- Xcode Komut Satırı Araçları (Swift 5.9 veya üstü). Tam Xcode gerekmez.
  Kontrol: `xcrun --find swiftc` ve `swiftc --version`
- Başka bağımlılık yok: Homebrew, paket yöneticisi veya internetten indirme gerekmez.

## Kurulum

1. macOS sürümünü kontrol et. 14'ten eskiyse kullanıcıya uygulamanın bu sürümde
   çalışmayacağını söyle ve dur.
2. `xcrun --find swiftc` başarısızsa Komut Satırı Araçları kurulu değildir.
   `xcode-select --install` bir sistem penceresi açar: kullanıcıdan pencerede
   "Yükle"ye basmasını ve kurulum bitince haber vermesini iste. Bitince devam et.
3. Bu klasörde çalıştır:

   ```bash
   ./build.sh --install
   ```

   Derler, Uygulamalar klasörüne (`/Applications/Wi-Fi Kullanımı.app`) kurar ve açar
   (1–3 dakika). Hesap yönetici değilse ev klasöründeki `~/Applications`'a kurar.
   Derleme klasöründe ikinci bir kopya bırakmaz.
4. Doğrula: `pgrep -lx WiFiKullanim` bir süreç, `pgrep -f "^/usr/bin/nettop -d"`
   bir nettop süreci göstermeli.
5. Kullanıcıya aşağıdaki ilk kullanım notlarını aktar.

## İlk kullanım notları (kullanıcıya söyle)

- Menü çubuğunda ↑/↓ hız göstergesi belirir; tıklayınca ayrıntılar açılır.
  ⚙ › "Menü çubuğunda göster" ile simge, hız, bugünkü toplam ve CPU sıcaklığı
  birlikte ya da ayrı ayrı seçilebilir.
  Menü çubuğu doluysa simge kamera çentiğinin arkasında kalabilir: ⌘ tuşuna basılı
  tutup diğer simgeleri sürükleyerek yer açılabilir.
- Wi-Fi'ye bağlıyken ilk açılışta macOS konum izni penceresi çıkar: macOS ağın
  adını yalnızca bu izinle gösterir; konum okunmaz. İzin verilmesi önerilir.
  Verilmezse ölçüm yine doğrudur ama ağlar "Adı bilinmeyen ağ" olarak görünür;
  izin sonradan verilirse (açılır penceredeki "Ağ adını göster" düğmesi) o
  bağlantının kullanımı doğru ağa aktarılır. İzin, uygulama yeniden derlenip
  güncellense de korunur.
- Uygulama oturum açılışında kendiliğinden başlar (⚙ menüsünden kapatılabilir).
  macOS bu sırada "arka plan öğesi eklendi" bildirimi gösterebilir.
- "Bu Ay" ayın 1'inden başlar. İnternet faturası başka bir günde kesiliyorsa
  ⚙ › "Bu Ay" başlangıcı menüsünden o gün seçilebilir.
- Ayrıntılı istatistikler: açılır penceredeki "İstatistikler" düğmesi (⌘I);
  grafikteki ‹ › oklarıyla (⌘← / ⌘→) dönemler arasında gezilir.
- Uygulama yalnızca kurulduğu andan itibaren ölçer; önceki kullanım bilinemez.
- Veriler yalnızca bu Mac'te tutulur: `~/Library/Application Support/WiFiKullanim/`
  (son 35 gün `usage.json`'da, daha eskisi `gecmis.json` arşivinde; günlük yedekler
  `Yedekler/` klasöründe).

## Doğrulama testi (isteğe bağlı)

`scripts/verify.sh`, bilinen boyutta dosyalar indirip uygulamanın ölçümünü
macOS çekirdeğinin kendi sayaçlarıyla karşılaştırır. Yaklaşık 52 MB internet
kullanır ve 3–5 dakika sürer; kullanıcıya sormadan çalıştırma.

## Sorun giderme

- Derleme hatası: `swiftc --version` çıktısını kullanıcıya göster. Swift 5.9'dan
  eskiyse Komut Satırı Araçlarını güncellemesini öner (Sistem Ayarları ›
  Genel › Yazılım Güncelleme ya da `xcode-select --install`).
- Simge görünmüyor: süreç çalışıyorsa simge büyük ihtimalle menü çubuğunda
  yer olmadığı için gizlidir (yukarıdaki ⌘-sürükle notu).
- Normal kaynak kullanımı: uygulama ~%1, nettop ~%1 CPU; bellek ~30 MB (açılır
  pencere ya da İstatistikler açılınca artar).

## Kaldırma

Silme komutlarını kullanıcı onaylamadan çalıştırma.

1. ⚙ menüsünden "Oturum açılışında başlat" işaretini kaldır (ya da Sistem
   Ayarları › Genel › Giriş Öğeleri).
2. Menü çubuğu simgesine sağ tıkla › "Wi-Fi Kullanımı'ndan Çık"
   (ya da `pkill -x WiFiKullanim`).
3. Uygulamayı çöpe at: `/Applications/Wi-Fi Kullanımı.app`
   (yönetici olmayan hesapta `~/Applications/Wi-Fi Kullanımı.app`)
4. Verileri de silmek için: `rm -rf ~/Library/Application\ Support/WiFiKullanim`
   ve `defaults delete com.bekir.wifikullanim`

## Nasıl çalışır (kısaca)

- Toplam: Wi-Fi arayüzünün çekirdek bayt sayaçları (64 bit), saniyede bir okunur.
- Uygulama bazında: macOS'un `/usr/bin/nettop` aracı, 2 saniyede bir; yönetici
  yetkisi gerekmez. Yerel ağ duyuruları (mDNS, NetBIOS, SSDP…) her dinleyen
  uygulamada ayrı sayıldığı için uygulamalara yazılmaz; toplamda bir kez sayılır.
- Sunucu sahibi: sunucunun güvenlik sertifikası (adres başına bir kez, birkaç KB),
  büyük sağlayıcıların yayımlanmış adres aralıkları ve ters DNS.
- Kod: `Sources/main.swift` (menü çubuğu, pencereler), `UsageModel.swift` (veri,
  kayıt, yedek, 35 günden eski günlerin arşivi), `NettopMonitor.swift`, `DestinationClassifier.swift`,
  `Stats.swift` (istatistik penceresi), `PopoverView.swift` (açılır pencere).
