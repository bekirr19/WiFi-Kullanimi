# Wi-Fi Kullanımı

Mac'inde Wi-Fi'dan ne kadar internet kullandığını gösteren küçük bir menü çubuğu
uygulaması.

## Neler yapar

- Menü çubuğunda anlık indirme/yükleme hızı, bugünkü toplam, CPU sıcaklığı ya da
  sadece simge (birlikte de seçilebilir).
- Bugün / Bu Ay toplamları, ağ bazında (ev, iş, kafe…); tüm geçmiş İstatistikler penceresinde.
- Hangi uygulamanın ne kadar kullandığı. Bir uygulamaya tıklayınca trafiğinin
  hangi şirketlerin sunucularına gittiği görünür (YouTube, Google,
  Instagram / Facebook…).
- İstatistik penceresi: tarih seçimi, günlük ve saatlik grafikler, oklarla
  dönemler arasında gezinme.
- "Bu Ay"ı internet faturanın kesildiği günden başlatma.
- CPU, GPU, SSD ve pil sıcaklıkları (M2 çiplerde CPU ve GPU ayrı; diğer çiplerde
  sensörlere göre tek çip sıcaklığı görünebilir ya da görünmeyebilir).
- Veri kaybına karşı günlük otomatik yedek.

## Kurulum

**En kolayı:** Bu klasörü Claude Code'da açıp "kur" de. Claude, `CLAUDE.md`
dosyasındaki adımları izleyerek derler ve kurar.

**Elle:** Terminal'de bu klasöre gelip şunu çalıştır:

```bash
./build.sh --install
```

Swift derleyicisi yoksa betik sana `xcode-select --install` komutunu söyler;
açılan pencerede "Yükle"ye bas, bitince komutu tekrar çalıştır.

Gereksinim: macOS 14 (Sonoma) veya üstü ve ücretsiz Xcode Komut Satırı Araçları.

## Gizlilik

- Tüm veriler yalnızca senin Mac'inde kalır; hiçbir yere gönderilmez, hesap
  gerekmez.
- Sunucuları tanımak için uygulama, uygulamalarının zaten bağlandığı sunuculara
  adres başına bir kez kısa bir bağlantı açıp güvenlik sertifikasını okur
  (birkaç KB). Bunun dışında hiçbir yere bağlanmaz.
- Konum izni yalnızca Wi-Fi ağının adını görmek için gerekir (macOS kuralı);
  konumun okunmaz. İzin vermesen de ölçüm aynı doğrulukta çalışır, sadece ağ
  adları görünmez; izni sonradan verirsen o ana kadarki kullanım doğru ağa eklenir.

## Bilinen sınırlar

- Yalnızca Wi-Fi trafiği sayılır; Ethernet veya iPhone'dan internet paylaşımı
  sayılmaz.
- Kurulumdan önceki kullanım bilinemez.
- Sunucu dökümü yaklaşıktır. "Birçok site" yazan şirketler (Cloudflare, Akamai,
  Amazon) binlerce siteyi barındırdığı için hangi site olduğu ayırt edilemez.

## Kaldırma

1. ⚙ menüsünden "Oturum açılışında başlat" işaretini kaldır.
2. Menü çubuğu simgesine sağ tıkla › "Wi-Fi Kullanımı'ndan Çık".
3. Uygulamalar klasöründeki "Wi-Fi Kullanımı"nı çöpe at.
4. Verileri de silmek istersen: `~/Library/Application Support/WiFiKullanim`
   klasörünü sil.
