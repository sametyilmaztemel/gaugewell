# Claude Manager

Birden fazla Claude Desktop profilini açan ve hesap başına token tüketimini menü çubuğunda gösteren macOS uygulaması.

## Kurulum

macOS 15 ya da üstü ve Command Line Tools yeterli, Xcode gerekmez.

```bash
./script/build.sh --install
```

Uygulama `/Applications/Claude Manager.app` olarak kurulur ve açılır. Profil açma ve SSH eşitleme, `~/.local/bin/claude-manager` komutunu kullanır. Yoksa:

```bash
install -m 700 cli/claude-manager ~/.local/bin/claude-manager
```

## Ne gösterir

- Bugün, 7 gün, 30 gün ve tüm kayıtlar için hesap başına token. Satıra tıklayınca girdi, çıktı, önbellek ve model dökümü açılır.
- Son 14 günün hesap renkleriyle grafiği.
- Profiller: hangi hesapta, hangi sürümde, açık mı. Aç, Kapat ve Güncelle düğmeleri. Güncelle, açık profillerin hepsini kapatır, kurulumu bekler ve yeniden açar. Hiçbiri zorla kapatılmaz.
- Her Claude hesabının e-postası, 5 saatlik ve haftalık limitinden kalan yüzde, yenilenmesine kalan süre.
- Claude güncellemesi beklerken uyarı. Güncelleme ancak bütün profiller kapanınca kurulur, o zamana kadar boşta kalan pencereler kendini kapatır.
- Codex hesaplarının limitleri, OpenRouter ve DeepSeek bakiyeleri.

Hesaplar e-postayla görünür. Satıra sağ tıklayıp ad verebilirsin, e-posta altında kalır.

## Hesap ekleme

| Sağlayıcı | Giriş | Gerekenler |
|---|---|---|
| Claude | Tarayıcı, resmî `claude auth login` | Claude uygulaması (içindeki Claude Code kullanılır) |
| Codex | Tarayıcı, resmî `codex login` | ChatGPT uygulaması (içindeki `codex` kullanılır) |
| OpenRouter, DeepSeek | API anahtarı | |

Hesap satırındaki "Canlı limit için giriş yap…" ya da "Hesap ekle" menüsünü kullan. Tarayıcıda başka bir hesap açıksa giriş sayfasında hesabı değiştir. Kaldırmak için dişliden ayarları aç, hesapları işaretle, "Seçilenleri kaldır…"a bas. Buradaki giriş kapanır, token geçmişi kalır, Claude hesabı "Kaldırılanlar"dan geri gelir, diğerlerini yeniden eklemek gerekir. Claude uygulamasındaki oturumlara dokunmaz. Limitler 5 dakikada bir okunur, okumak token harcamaz. Giriş yapılmamış hesapta Claude uygulamasının ara sıra kaydettiği son yüzde, o limit yenilenene kadar yaşıyla görünür.

## Sayılar nereden geliyor

| Bilgi | Kaynak |
|---|---|
| Token | `~/.claude/projects/**/*.jsonl` içindeki `usage` alanları |
| Mesajın hesabı | Kayıttaki `userEmail` alanı, yani o an giriş yapılmış hesap |
| E-posta yoksa oturumun hesabı | `<profil>/claude-code-sessions/<hesap>/<kuruluş>/*.json` |
| Profilin şimdiki hesabı | `<profil>/config.json` içindeki `lastKnownAccountUuid` |
| Mesajı olmayan yeni hesabın e-postası | `~/.claude.json` ve yanındaki kopyalarda `oauthAccount`, yoksa buradaki giriş ya da elle yazılan |
| Son bilinen limit | `<profil>/plan-usage-history.json` |
| Claude limiti | `claude` aracının `get_usage` isteği |
| Codex limiti | `codex app-server`, `account/rateLimits/read` |
| Bakiyeler | `openrouter.ai/api/v1/key`, `api.deepseek.com/user/balance` |

- Aynı mesaj birden çok satırda geçer. Mesaj kimliğine göre bir kez sayılır.
- Bir oturum başka hesaba taşındıysa eski mesajlar eski hesapta kalır.
- Yardımcı ajanlar ana oturumun hesabına yazılır.
- Claude Desktop'ın SSH ile açtığı oturumlar dahildir, çünkü kayıtları Mac'e de iner.
- **Dahil olmayanlar:** sunucuda doğrudan çalışan Claude Code (örneğin Omnigent), claude.ai ve telefon sohbetleri.
- Toplamın çoğu önbellekten okunandır: her turda konuşma geçmişi yeniden okunur. "Yeni" satırı bunu ayırır. Token sayısı limit yüzdesiyle aynı şey değildir.

## Gizlilik

Uygulama kendisi yalnızca OpenRouter ve DeepSeek'e bağlanır, o da API anahtarı eklediysen. "Güncellemeyi denetle"ye basınca `downloads.claude.ai` adresinden son sürüm numarasını okur. Claude ve Codex girişini resmî araçlar yapar. Uygulama her hesap için `~/Library/Application Support/ClaudeManager/hesaplar/` altında ayrı bir klasör verir, araç imzasını denetler ve giriş anahtarını okumaz. Claude kendi anahtarını Anahtar Zinciri'nde, Codex o klasördeki `auth.json` dosyasında tutar. Bu klasörü paylaşma. API anahtarları Anahtar Zinciri'ndedir. `hesaplar.json` dosyasında eklenen hesapların e-postası, hesap kimliği, kuruluşu, planı, son limiti ya da bakiyesi ve son hatası durur, giriş anahtarı durmaz.

Çerezler açılmaz. `config.json` dosyasında Claude'un giriş önbelleği de durur; dosya bellekte okunur ama yalnızca hesap kimliği alınır. `~/.claude.json` ve kopyaları da bellekte okunur, yalnızca hesap kimliği ve e-posta alınır. `~/Library/Application Support/ClaudeManager/defter.plist` dosyasına token sayılarını, zamanı, modeli, oturum ve hesap kimliklerini, hesap e-postalarını, kayıt dosyalarının yollarını yazar. Konuşma metni yazmaz. Claude eski kayıtları silse de bu geçmiş kalır.

## Geliştirme

```bash
./script/test.sh                                   # testler
.build/release/ClaudeManager --json                # panelin toplamları
.build/release/ClaudeManager --snapshot a.png week # panelin görüntüsü
.build/release/ClaudeManager --add-claude a@b.com  # hesabı girişsiz listeye ekler, uygulama kapalıyken
```

Limit hızı hesabı [OpenUsage](https://github.com/robinebers/openusage) projesinden alındı, bkz. [THIRD_PARTY.md](THIRD_PARTY.md).
