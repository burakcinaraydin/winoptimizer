# WinOptimizer

Windows 11 için geliştirilmekte olan hafif, modern bir sistem optimizasyon aracı.
Bu repo şu an **UI prototip** aşamasındadır — tüm arayüz `windows_optimizer_clean.html` dosyasında HTML/CSS/JS ile tasarlanmış olup gerçek sistem işlemleri henüz entegre edilmemiştir.

---

## Ekran Görüntüsü

> Prototip tarayıcıda açılarak tüm sekmeler incelenebilir.

---

## Özellikler (Planlanan)

### Windows
Sistem ayarları, gizlilik ve telemetri, Windows Update kontrolü, görev çubuğu özelleştirme, oyun/performans tweaks.

| Kategori | İçerik |
|---|---|
| Sistem | Recall devre dışı, Long Path, TPM bypass, VBS, klasik fotoğraf görüntüleyici |
| Gizlilik & Telemetri | Telemetri, Cortana, MS reklamları, Edge/Office telemetri, Copilot |
| Windows Update | Otomatik güncelleme durdurma, Store, Insider, sürücü güncellemeleri |
| Görev Çubuğu & UI | Sol hizalama, Widgets, Search ikonu, kompakt mod, klasik sağ tık menüsü |
| Oyun & Performans | Game Mode, Game Bar, HPET, UTC, OneDrive |

### UWP Uygulama Yöneticisi
- Önceden yüklenmiş Windows uygulamalarını listeler
- Arama / toplu seçim / kaldırma
- Güvenlik seviyesi rozetleri: **Kaldırılabilir** · **Dikkatli** · **Kritik**

### Başlangıç Yöneticisi
- Registry ve Startup klasöründeki öğeleri tablo halinde listeler
  (`HKLM:Run`, `HKCU:Run`, `HKLMWoW:Run`, `LMStartupFolder`)
- Seçili öğeleri devre dışı bırakma / yedekleme

### Uygulama Yükleyici
- GitHub Releases üzerinden otomatik en son sürüm indirme
- Kategoriler: Araçlar · İnternet · Kodlama · Medya · Sistem
- Dahil olan uygulamalar: 7-Zip, Firefox, Brave, Ungoogled Chromium, Tor Browser, Notepad++, VSCodium, Git, VLC, GIMP, LibreOffice, RustDesk ve daha fazlası
- İndirme sonrası otomatik kurulum seçeneği

### Disk Temizleyici
Geçici dosyalar, önbellek, tarayıcı geçmişi, çöp kutusu, eski Windows güncellemeleri, hata günlükleri, küçük resim önbelleği — toplam boyut göstergesiyle.

### DNS & Ping
- Ağ adaptörü seçimi
- Hazır DNS profilleri: Cloudflare · Google · Quad9 · OpenDNS · Özel
- DNS önbelleği temizleme
- Anlık ping testi (domain/IP girişi)

### Donanım Bilgisi
CPU, GPU, RAM, depolama, ağ adaptörü ve çevre birimlerini listeler.
Raporu panoya kopyalama / dosya olarak kaydetme.

### Seçenekler
- Hızlı erişim menüsü, Windows ile başlatma, otomatik güncelleme
- Dil seçimi (TR / EN / DE / FR / ES)
- Tema rengi (8 renk seçeneği, gerçek zamanlı önizleme)
- Güncelleme kontrolü ve sorun giderme araçları

---

## Teknik Detaylar (Prototip)

| Özellik | Detay |
|---|---|
| Dil | Saf HTML + CSS + Vanilla JS (bağımlılık yok) |
| Tema | Koyu (dark), CSS custom properties ile |
| Varsayılan vurgu rengi | `#8b5cf6` (mor) — çalışma anında değiştirilebilir |
| Sekme sistemi | `go(index, el)` fonksiyonu ile dinamik içerik render |
| Durum çubuğu | `st(msg, ok)` — yeşil/mor/kırmızı gösterge + mesaj |
| Yedek | `backup()` — ileride registry snapshot alacak |

---

## Dizin Yapısı

```
WinOptimizer/
├── windows_optimizer_clean.html   # UI prototipi
└── README.md
```

Gerçek uygulama geliştirme aşamasında eklenecek yapı:

```
WinOptimizer/
├── src/
│   ├── UI/                        # WPF / WinUI arayüzü
│   ├── Core/                      # Optimizasyon mantığı
│   ├── Modules/
│   │   ├── WindowsTweaks.cs
│   │   ├── UWPManager.cs
│   │   ├── StartupManager.cs
│   │   ├── AppInstaller.cs
│   │   ├── DiskCleaner.cs
│   │   ├── DNSManager.cs
│   │   └── HardwareInfo.cs
│   └── Backup/                    # Registry yedekleme
├── windows_optimizer_clean.html   # UI referans prototipi
└── README.md
```

---

## Geliştirme Yol Haritası

- [x] UI prototipi (HTML/CSS/JS)
- [ ] Proje iskeleti oluşturma (C# / WPF veya WinUI 3)
- [ ] Registry okuma/yazma altyapısı
- [ ] Her modülün gerçek sistem entegrasyonu
- [ ] Registry yedekleme & geri yükleme
- [ ] GitHub Releases API entegrasyonu (uygulama yükleyici)
- [ ] Çoklu dil desteği
- [ ] Kod imzalama & installer

---

## Gereksinimler (Planlanan)

- Windows 10 21H2+ / Windows 11
- .NET 4.8 veya .NET 8+
- Yönetici (Administrator) izni

---

## Lisans

Henüz belirlenmedi.
