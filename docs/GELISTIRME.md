# Geliştirme ve telefona kurma rehberi

Bu dosya, uygulamanın nasıl derlendiğini ve Oguz'un telefonuna nasıl
kurulduğunu adım adım anlatır. Teknik ayrıntılar en altta.

## Nasıl çalışıyor (kısaca)

1. Claude kodu yazar ve bir **PR** (değişiklik önerisi) açar.
2. GitHub, kendi Mac bilgisayarlarında uygulamayı otomatik **derler**
   (koddan çalışan uygulama dosyası üretir) ve **testleri** çalıştırır.
   Senin Mac'in olması gerekmez.
3. Sonuçta `.ipa` adlı bir dosya çıkar; bu, iPhone uygulama dosyasıdır.
4. Bu dosyayı ücretsiz yolla kendi iPhone'una kurarsın.

## Derlenmiş uygulamayı indirme

1. GitHub'da depoya gir → üstte **Actions** sekmesi.
2. Soldan **iOS** → listedeki en üstteki yeşil tikli çalışmaya tıkla.
3. Sayfanın altında **Artifacts** bölümünde **TravelApp-imzasiz-ipa**'ya
   tıkla. Bir `.zip` iner; içinden `TravelApp-imzasiz.ipa` çıkar.
4. Dosya 7 gün saklanır; sonra yeni bir derleme gerekir.

## TestFlight kurulmadan önce: iPhone'a elle kurma (Sideloadly)

Sideloadly, Apple hesabınla uygulamayı imzalayıp telefona kuran
ücretsiz bir programdır. Oguz Mac kullanıyor; aşağıdaki adımlar Mac'e
göredir.

1. Bilgisayara **Sideloadly**'yi kur: sideloadly.io → *Download*.
   - Açarken "geliştiricisi doğrulanamadı" uyarısı çıkarsa: **Sistem
     Ayarları → Gizlilik ve Güvenlik** → aşağıda *Yine de Aç*.
2. iPhone'u kabloyla bilgisayara tak; telefonda **"Bu bilgisayara güven"**
   sorusuna *Güven* de.
3. Sideloadly'yi aç → `.ipa` dosyasını pencereye sürükle → **Apple ID**
   kutusuna Apple e-postanı yaz → **Start**. Şifreni Sideloadly sorar;
   bu şifre yalnızca Apple'a gider, sohbete asla yazma.
   - İstersen bu iş için ayrı, ücretsiz bir Apple ID açabilirsin; ana
     hesabını üçüncü taraf programa vermemiş olursun.
4. iPhone'da: **Ayarlar → Gizlilik ve Güvenlik → Geliştirici Modu** →
   aç (telefon yeniden başlar).
5. iPhone'da: **Ayarlar → Genel → VPN ve Cihaz Yönetimi** → Apple
   ID'ne dokun → **Güven**.
6. Uygulama ana ekranda. **7 gün** sonra açılmaz hale gelir; aynı
   adımlarla yeniden kur (Sideloadly bunu otomatik de yapabilir).

## TestFlight kurulumu (bir kez yapılır)

TestFlight, Apple'ın test uygulamasıdır: yeni sürümler telefonuna
kendiliğinden gelir ve 7 gün sınırı yoktur. Oguz'un mevcut Apple
Developer hesabı kullanılır. Hiçbir bilgiyi sohbete yapıştırma; hepsi
Apple'ın ve GitHub'ın kendi sayfalarına girilir.

**1. Uygulama kimliğini kaydet**
developer.apple.com/account → **Certificates, IDs & Profiles** → soldan
**Identifiers** → mavi **(+)** → **App IDs** → *Continue* → **App** →
*Continue* → *Description*: `TravelApp`, *Bundle ID*: **Explicit** ve
`io.travelapp.ios` → *Continue* → **Register**.

**2. App Store Connect'te uygulamayı oluştur**
appstoreconnect.apple.com → **Apps** → sol üstte **(+)** → **New App** →
*Platforms*: iOS; *Name*: App Store'da görünecek ad (başkası almışsa
"TravelApp Rehber" gibi bir ad dene; sonra değiştirilebilir); *Primary
Language*: Turkish; *Bundle ID*: listeden `io.travelapp.ios`;
*SKU*: `travelapp`; *User Access*: Full Access → **Create**.

**3. API anahtarı oluştur** (GitHub'ın senin adına yükleme yapabilmesi için)
App Store Connect → **Users and Access** → üstte **Integrations** →
soldan **App Store Connect API** → **Team Keys** (ilk kez giriyorsan
önce *Request Access* çıkar, onayla) → **(+)** → *Name*: `GitHub`,
*Access*: **Admin** → **Generate**.
- Satırdaki **Download** ile `.p8` dosyasını indir. **Bu dosya yalnızca
  bir kez indirilebilir.**
- Aynı sayfada iki bilgiyi gör: tablonun üstünde **Issuer ID**,
  anahtarın satırında **Key ID**.

**4. Team ID'yi bul**
developer.apple.com/account → aşağıda **Membership details** →
**Team ID**.

**5. Dört bilgiyi GitHub Secrets'a gir**
GitHub'da depo → üstte **Settings** → soldan **Secrets and variables** →
**Actions** → **New repository secret**. Her biri için *Name* ve
*Secret* kutusunu doldurup **Add secret**:

| Name | Secret kutusuna ne girilecek |
|---|---|
| `ASC_KEY_ID` | 3. adımdaki Key ID |
| `ASC_ISSUER_ID` | 3. adımdaki Issuer ID |
| `APPLE_TEAM_ID` | 4. adımdaki Team ID |
| `ASC_KEY_P8` | `.p8` dosyasının içeriğinin tamamı: Finder → İndirilenler → `AuthKey_….p8` dosyasına sağ tık → *Birlikte Aç* → *TextEdit* → Cmd+A, Cmd+C → kutuya yapıştır (BEGIN ve END satırları dahil) |

Sonra `.p8` dosyasını güvenli bir yere taşı ya da sil.

**6. İlk yüklemeyi başlat**
GitHub'da depo → **Actions** → soldan **TestFlight** → sağda **Run
workflow** → yeşil **Run workflow**. 5-10 dakika sürer. Yeşil tik
gelince App Store Connect → uygulaman → **TestFlight** sekmesinde sürüm
önce "Processing" görünür, 10-30 dakika içinde hazır olur.

**7. Kendini test eden olarak ekle**
App Store Connect → uygulaman → **TestFlight** → solda **Internal
Testing** yanındaki **(+)** → grup adı `Ben` → kendi hesabını ekle.
iPhone'da App Store'dan **TestFlight** uygulamasını indir, aynı Apple
hesabıyla gir → TravelApp görünür → **Yükle**.

Bundan sonra her yeni sürüm için yalnızca 6. adımı tekrarlaman yeterli.

## Ücretsiz kotalar

- Depo özel (private) olduğu için GitHub'ın ücretsiz Actions kotası
  ayda 2.000 dakikadır; Mac bilgisayarlar 10 kat sayıldığından bu
  yaklaşık **200 Mac dakikası** eder (bir derleme ~5-10 dk, ayda ~20-40
  derleme). Kota dolarsa derlemeler ay sonuna kadar durur; GitHub'da
  harcama limiti varsayılan olarak 0 olduğu için **ücret çıkmaz**.
- Derleme yalnızca `ios/` klasörü değişince çalışır; doküman
  değişiklikleri kota harcamaz.

## Teknik ayrıntılar (Claude ve geliştiriciler için)

- Kod: `ios/` — Swift + SwiftUI, iOS 17+, yalnızca iPhone.
- Xcode projesi elle tutulmaz; `ios/project.yml`'den
  [XcodeGen](https://github.com/yonaskolb/XcodeGen) ile üretilir
  (`cd ios && xcodegen generate`).
- Derleme işi: `.github/workflows/ios.yml` — simülatörde test, sonra
  imzasız `.ipa` üretip artifact olarak yükler.
- TestFlight işi: `.github/workflows/testflight.yml` — elle başlatılır;
  App Store Connect API anahtarıyla otomatik imzalar (`-allowProvisioningUpdates`),
  derleme numarası olarak çalışma numarasını kullanır, `ios/ExportOptions.plist`
  ile doğrudan yükler.
- Paket kimliği (bundle id): `io.travelapp.ios`.
- Dil: geliştirme dili Türkçe; İngilizce çeviriler
  `ios/TravelApp/en.lproj/Localizable.strings`.

## Yapay zekâ anahtarları (isteğe bağlı, ücretsiz)

Fotoğraftan ve kopyalanan yazıdan yer bulma, Google Gemini ve Groq'un
ücretsiz katmanlarını birlikte kullanır. İkisi de kredi kartı istemez.
Anahtarı olmayan servis kapalı kalır; uygulama yine çalışır.

1. **Gemini:** aistudio.google.com → Google hesabınla gir → sol üstte
   *Get API key* → *Create API key* → anahtarı kopyala.
2. **Groq:** console.groq.com → hesap aç → sol menüde *API Keys* →
   *Create API Key* → bir ad ver → anahtarı kopyala.
3. GitHub'da depoya gir → üstte *Settings* → soldan *Secrets and
   variables* → *Actions* → *New repository secret*:
   - Name: `GEMINI_API_KEY`, Secret: Gemini anahtarı → *Add secret*
   - Name: `GROQ_API_KEY`, Secret: Groq anahtarı → *Add secret*

Anahtarlar bir sonraki TestFlight yüklemesinde uygulamaya girer.
Anahtarı sohbete yapıştırma.

## Supabase (gezi paylaşımı ve profil, ücretsiz katman)

Apple ile giriş, profil, herkese açık geziler ve gezilerde arama bu
projeye ayrı açılan ücretsiz Supabase projesinde durur (başka projenin
Supabase'i kullanılmaz). Kurulum bir kez yapılır:

1. supabase.com → *New project* (plan **Free**), bölge **Central EU
   (Frankfurt)**; şifreyi şifre yöneticine kaydet.
2. Üstte **Connect**: *Session pooler* adresini kopyala, `[YOUR-PASSWORD]`
   yerine şifreni koy. Uygulama sekmesinden **Project URL** ve **anon
   (publishable) key**'i kopyala.
3. GitHub → depo → *Settings* → *Secrets and variables* → *Actions* →
   *New repository secret*: `SUPABASE_URL`, `SUPABASE_ANON_KEY`,
   `SUPABASE_DB_URL` (şifreli adres).
4. Supabase → *Authentication* → *Sign In / Providers* → **Apple** → aç,
   *Client IDs*: `io.travelapp.ios` → *Save*.
5. GitHub → *Actions* → **Supabase** → *Run workflow*: tablolar kurulur
   (`supabase/migrations`). Sonra **TestFlight** → *Run workflow*.

**Google ile giriş** (isteğe bağlı; yapılınca uygulamada "Google ile giriş
yap" düğmesi kendiliğinden görünür):

1. console.cloud.google.com → Maps projesi → **Google Auth Platform** →
   *Get started*: App name `TravelApp`, destek e-postası, Audience
   **External**.
2. **Clients** → *Create client* → **Web application** → *Authorized
   redirect URIs*: `https://<proje>.supabase.co/auth/v1/callback` →
   Client ID ve Client secret'ı kopyala.
3. **Audience** → **Publish app** (yoksa yalnızca test kullanıcıları girer).
4. Supabase → *Authentication* → *Sign In / Providers* → **Google** → aç,
   Client ID ve secret'ı gir → *Save*.
5. Supabase → *Authentication* → **URL Configuration** → *Redirect URLs* →
   `io.travelapp.ios://auth-callback` ekle.

Uygulama Google'ın kendi kütüphanesini kullanmaz: Supabase'in
`/auth/v1/authorize?provider=google` sayfası uygulama içi tarayıcı
penceresinde (ASWebAuthenticationSession) açılır, dönüşteki kod PKCE ile
oturuma çevrilir. Hangi giriş yollarının açık olduğu `/auth/v1/settings`'ten
okunur.

Teknik: tablolar `profiles` ve `shared_trips`; satır kuralları (RLS)
herkesin okumasına, yalnızca sahibinin yazmasına izin verir. Hesabı silme
`delete_my_account()` ile (profil ve paylaşımlar da silinir). TestFlight
imzasında `ios/scripts/asc_signing.py` uygulama kimliğinde "Sign in with
Apple"ı açar; açamazsa uygulama bu izinsiz imzalanır (iş uyarı verir).
Ücretsiz katman dolarsa Supabase durur, ücret çıkmaz.

## Yönetim paneli ve analiz (2026-12-25)

Adres: https://amy60946.github.io/travel-app/panel/ (yalnızca yönetici e-postasıyla girilir).
Aynı sitede tanıtım sayfası (`/travel-app/`) ve gizlilik politikası (`/travel-app/gizlilik.html`) var;
Google giriş ekranını yayına almak ve App Store için bu iki adres gerekir.

Neler var:
- **Özet:** bugün / 7 gün / 30 gün aktif cihaz, yeni cihaz, geri gelme oranı (1., 7., 30. gün), hesap ve paylaşılan gezi sayısı.
- **Kullanım:** hangi özellik ne kadar kullanılıyor, en çok planlanan şehirler, dil ve sürüm dağılımı.
- **Kotalar:** Google (yer bilgisi, arama, fotoğraf, yol tarifi), Google sesi ve Geoapify'ın bu ayki kullanımı, ücretsiz sınıra göre (telefonların bildirdiği sayılar; kesin rakam Google Cloud faturasında).
- **Hatalar:** servis hataları (403, 429...) ve Apple'ın çökme / donma raporları (MetricKit).
- **Geri bildirim:** uygulamada Profil → "Geri bildirim gönder" ile gelen mesajlar.
- **Geziler:** bildirilen ve bütün paylaşılan geziler; "Gizle" ile gezi herkese kapanır.
- **Ayarlar:** Google, Google sesi, Geoapify ve yapay zekâyı uzaktan kapatma; telefon başı günlük sınırlar.

Nasıl çalışıyor:
- Uygulama olayları telefonda biriktirir, Supabase'e `rpc/track` ile toplu gönderir. Rastgele cihaz kimliği; hesap, konum, ad, e-posta yok. Profil → "Anonim kullanım verisi" kapatılınca gönderilmiş kayıtlar da silinir.
- Tablolar `supabase/migrations/20261225090000_yonetim.sql`; uygulama tablolara doğrudan erişemez, yalnızca fonksiyonları çağırır. Panel fonksiyonları (`admin_*`) girişin `private.admins` listesindeki doğrulanmış e-postaya ait olduğunu denetler.
- Günlük bakım Supabase'in içinde (pg_cron, her gün 06:17 TSİ): günlük özet, olayları 60 gün / çökme raporlarını 90 gün sonra silme. GitHub'daki `Yönetim bakımı` işi 6 günde bir Supabase'i uyanık tutar (ücretsiz proje 7 gün boşta kalınca duruyor) ve yönetici e-postasını kaydeder. Not: GitHub, 60 gün hiç değişiklik olmayan açık depolarda zamanlanmış işleri durdurur; öyle olursa Actions'ta işi yeniden etkinleştir.
- `Site` işi `site/` klasörünü GitHub Pages'e yayınlar; panelin Supabase adresi ve herkese açık anahtarı Secrets'tan eklenir.

Kurulum (bir kez, Oguz):
1. GitHub → depo → **Settings** → soldan **Pages** → *Build and deployment* altında **Source: GitHub Actions**.
2. GitHub → depo → **Settings** → **Secrets and variables** → **Actions** → **New repository secret** → Name: `ADMIN_EMAIL`, Secret: panele gireceğin e-posta (uygulamada Google ile girdiğin adres).
3. Supabase → projen → soldan **Authentication** → **URL Configuration** → *Redirect URLs* → **Add URL** → `https://amy60946.github.io/travel-app/panel/` → **Save**.
4. GitHub → **Actions** → soldan **Supabase** → **Run workflow**; sonra **Site** → **Run workflow**.
5. Panele gir: Google ile (Google giriş ekranı "Testing" durumundaysa e-postan *Test users* listesinde olmalı) ya da e-posta bağlantısıyla.
