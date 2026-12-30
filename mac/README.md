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
- Profiller: açık mı, hangi hesapta, Claude'un kaydettiği son haftalık limit ve bu kaydın yaşı.
- OpenUsage kuruluysa ve verisi güncelse canlı limitler.

Hesap adları kimliğin ilk dört harfiyle gelir. Satıra sağ tıklayıp değiştirebilirsin.

## Sayılar nereden geliyor

| Bilgi | Kaynak |
|---|---|
| Token | `~/.claude/projects/**/*.jsonl` içindeki `usage` alanları |
| Oturumun hesabı | `<profil>/claude-code-sessions/<hesap>/<kuruluş>/*.json` |
| Profilin şimdiki hesabı | `<profil>/config.json` içindeki `lastKnownAccountUuid` |
| Haftalık limit | `<profil>/plan-usage-history.json` |
| Canlı limit | `OpenUsage.app` içindeki `openusage` komutunun önbelleği |

- Aynı mesaj birden çok satırda geçer. Mesaj kimliğine göre bir kez sayılır.
- Yardımcı ajanlar ana oturumun hesabına yazılır.
- Claude Desktop'ın SSH ile açtığı oturumlar dahildir, çünkü kayıtları Mac'e de iner.
- **Dahil olmayanlar:** sunucuda doğrudan çalışan Claude Code (örneğin Omnigent), claude.ai ve telefon sohbetleri.
- Toplamın çoğu önbellekten okunandır: her turda konuşma geçmişi yeniden okunur. "Yeni" satırı bunu ayırır. Token sayısı limit yüzdesiyle aynı şey değildir.

## Gizlilik

Uygulama ağa çıkmaz. Çerezleri ve Anahtar Zinciri'ni açmaz. `config.json` dosyasında Claude'un giriş önbelleği de durur; dosya bellekte okunur ama yalnızca hesap kimliği alınır. `~/Library/Application Support/ClaudeManager/defter.plist` dosyasına token sayılarını, zamanı, modeli, oturum ve hesap kimliklerini, kayıt dosyalarının yollarını yazar. Konuşma metni yazmaz. Claude eski kayıtları silse de bu geçmiş kalır.

## Geliştirme

```bash
./script/test.sh                                   # testler
.build/release/ClaudeManager --json                # panelin toplamları
.build/release/ClaudeManager --snapshot a.png week # panelin görüntüsü
```

Limit hızı hesabı [OpenUsage](https://github.com/robinebers/openusage) projesinden alındı, bkz. [THIRD_PARTY.md](THIRD_PARTY.md).
