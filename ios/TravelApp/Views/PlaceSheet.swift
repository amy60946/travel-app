import SwiftUI

/// Kayıtlı bir yere dokununca alttan açılan pencere (Google Maps gibi);
/// yerin bütün ayrıntısı burada ("Aç" adımı yok, Oguz 2026-11-02): ad, tür
/// ve yer imi; tek gün düğmesi (rotadaysa günü değiştirir, değilse rotaya
/// en yakın güne ekler) ve Yol tarifi (uygulamanın içinde); yana kayan
/// fotoğraflar (dokununca tam ekran), Dinle, Wikipedia yazısının tamamı ve
/// Google bilgileri. Üstte harita hep görünür ve kullanılabilir.
struct PlaceSheet: View {
    let placeID: UUID
    /// Şehir planından açıldıysa o gezi şehri (gün düğmesi onun günü).
    var stop: UUID?
    /// Rota boşsa "Rotaya ekle"nin ekleyeceği gün (şehir planında bakılan gün).
    var fallbackDay = 0
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var summary: WikipediaService.Summary?
    /// Yazının tamamı (başlık başlık); özetten sonra gelir.
    @State private var article: WikipediaService.Article?
    @State private var isLoadingArticle = false
    @State private var photos: [URL] = []
    /// Fotoğraflar sayfadan değil, yakında çekilenlerden mi geldi?
    @State private var photosAreNearby = false
    @State private var isLoading = true
    @State private var isLoadingPhotos = true
    /// Tam ekran açılan fotoğrafın sırası.
    @State private var viewerIndex: Int?
    @State private var guidance: GuidanceDestination?
    /// Google'dan puan, saatler, telefon, yorumlar (ve Wikipedia'da yoksa fotoğraflar).
    @State private var google: GooglePlaces.Details?
    /// Wikidata'dan yapım yılı, mimar, üslup, resmi site...
    @State private var facts: WikidataService.Facts?
    /// Wikivoyage'da gezginlerin yazdığı not (saat, fiyat).
    @State private var listing: WikivoyageListings.Listing?
    /// "Buna bakanlar şunlara da baktı" (Wikipedia okuma izleri).
    @State private var alsoRead: [WikipediaService.PopularPlace] = []
    @State private var editsNote = false
    /// "Rehbere sor" penceresi (bu yer hakkında sesli ya da yazılı soru).
    @State private var asksGuide = false

    var body: some View {
        if let place = store.place(placeID) {
            content(place)
                .task(id: placeID) { await load(place) }
                .task(id: placeID) {
                    google = nil
                    google = await GooglePlaces.shared.details(for: place, store: store)
                }
        }
    }

    /// Wikipedia'da yerin kendi fotoğrafı yoksa (restoran, kafe...) Google'ın fotoğrafları.
    private var usesGooglePhotos: Bool {
        guard let google, !google.photos.isEmpty else { return false }
        return !isLoadingPhotos && (photos.isEmpty || photosAreNearby)
    }

    private func content(_ place: Place) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(place)
                if let google { GooglePlaceInfo(details: google, showsPhotos: false, showsDetails: false) }
                actions(place)
                if usesGooglePhotos, let google {
                    GooglePlaceInfo(details: google, showsRating: false, showsDetails: false)
                } else {
                    photoStrip(place)
                }
                PlaceNoteCard(note: place.note) { editsNote = true }
                AskGuideCard { asksGuide = true }
                about(place)
                if let google { GooglePlaceInfo(details: google, showsRating: false, showsPhotos: false) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 40)
        }
        .background(.white)
        .font(Theme.body)
        .foregroundStyle(Theme.ink)
        // Bu yer çalıyorsa oynatıcı "Dinle" kartının kendisi; alttaki çubuk gizlenir.
        .narrationBarInset(hiding: place.name)
        .fullScreenCover(isPresented: Binding(get: { viewerIndex != nil }, set: { if !$0 { viewerIndex = nil } })) {
            PhotoViewer(photos: photos, index: viewerIndex ?? 0)
        }
        .fullScreenCover(item: $guidance) { GuidanceView(destination: $0) }
        .sheet(isPresented: $editsNote) { PlaceEditor(place: place, focusesNote: true) }
        .sheet(isPresented: $asksGuide) { GuideChatView(focus: place) }
    }

    private func header(_ place: Place) -> some View {
        HStack(alignment: .top, spacing: 12) {
            CategoryIcon(category: place.category, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(place.name).font(Theme.font(22, .bold)).lineLimit(2)
                Text(verbatim: "\(place.category.title) · \(place.city)")
                    .font(Theme.font(14))
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            CollectButton(item: .place(place), size: 30)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 30, height: 30)
                    .background(Theme.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Kapat"))
        }
    }

    /// Gün düğmesi (rotadaysa "2. gün ⌄", değilse "Rotaya ekle"), Gittim ve Yol tarifi.
    private func actions(_ place: Place) -> some View {
        HStack(spacing: 8) {
            PlanDayButton(place: place, stop: stop, fallbackDay: fallbackDay)
            VisitedButton(place: place)
            DirectionsButton { guidance = GuidanceDestination(place: place) }
        }
    }

    /// Yana kayan fotoğraflar; yüklenirken gri kutular (kutular da kayan
    /// şeridin içinde: ekrandan geniş olup pencereyi yana kaydırmasın).
    @ViewBuilder
    private func photoStrip(_ place: Place) -> some View {
        if isLoadingPhotos && photos.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(0..<2, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.surface)
                            .frame(width: 240, height: 170)
                    }
                }
            }
            .scrollDisabled(true)
            .padding(.horizontal, -20)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        } else if !photos.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                // Fotoğrafın sahibi ve lisansı tam ekranda ⓘ düğmesinde.
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(photos.enumerated()), id: \.offset) { index, url in
                            Button { PhotoViewer.present { viewerIndex = index } } label: {
                                Theme.surface
                                    .overlay {
                                        AsyncImage(url: url) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: {
                                            Theme.surface
                                        }
                                    }
                                    .frame(width: 240, height: 170)
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Fotoğrafı büyüt"))
                        }
                    }
                }
                .padding(.horizontal, -20)
                .contentMargins(.horizontal, 20, for: .scrollContent)
            }
        }
    }

    /// Dinle kartı, kısa bilgiler (gezgin notu, Wikidata) ve Wikipedia
    /// yazısı; uzun yazı bilgileri aşağıda bırakmasın diye bilgiler önce.
    @ViewBuilder
    private func about(_ place: Place) -> some View {
        if let summary {
            ListenCard(title: place.name, summary: summary, article: article)
            sourceCards
            if !alsoRead.isEmpty {
                AlsoReadSection(place: place, items: alsoRead, stop: stop, fallbackDay: fallbackDay)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Hakkında").font(Theme.headline)
                Text(summary.extract).font(Theme.body)
                if let article {
                    ArticleSections(article: article).padding(.top, 4)
                } else if isLoadingArticle {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Yazının devamı hazırlanıyor").font(Theme.font(13)).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 6)
                }
                WikipediaCredit(summary: summary)
            }
        } else if isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else if let listing {
            // Wikipedia yazısı yok: gezgin notu dinlenir.
            ListenCard(title: place.name, summary: listing.summary)
            sourceCards
        } else {
            Text("Bu yer hakkında Wikipedia'da yazı bulunamadı.")
                .font(Theme.font(14))
                .foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder
    private var sourceCards: some View {
        if let listing { TravelerNoteCard(listing: listing) }
        if let facts, !facts.isEmpty { PlaceFactsCard(facts: facts) }
    }

    /// Wikipedia sayfası yoksa yakındaki sayfalardan adı örtüşeni bulup
    /// yere kaydeder; fotoğraf sayfada yoksa yakında çekilenler gösterilir.
    private func load(_ place: Place) async {
        isLoading = true
        isLoadingPhotos = true
        summary = nil
        article = nil
        facts = nil
        listing = nil
        alsoRead = []
        photos = []
        photosAreNearby = false
        defer { isLoading = false }

        // Fotoğraflar yazıyı (çeviri sürebilir) beklemeden gelsin.
        let englishTitle = await store.wikipediaTitle(for: place)
        async let foundSummary = loadSummary(englishTitle)
        async let foundFacts = loadFacts(englishTitle)
        async let foundListing = WikivoyageListings.shared.listing(name: place.name, englishTitle: englishTitle,
                                                                   latitude: place.latitude, longitude: place.longitude)
        async let foundAlsoRead = AlsoReadSection.load(for: place, englishTitle: englishTitle)
        if let englishTitle { photos = await WikipediaService.shared.photos(englishTitle: englishTitle) }
        facts = await foundFacts
        // Wikipedia sayfasında fotoğraf yoksa Wikidata'daki fotoğraf.
        if photos.isEmpty, let image = facts?.imageURL { photos = [image] }
        if photos.isEmpty {
            photos = await WikipediaService.shared.nearbyPhotos(latitude: place.latitude, longitude: place.longitude)
            photosAreNearby = !photos.isEmpty
        }
        isLoadingPhotos = false
        summary = await foundSummary
        listing = await foundListing
        alsoRead = await foundAlsoRead
        // Yazının tamamı (çevirisi sürebilir) özetten sonra.
        if let englishTitle, summary != nil {
            isLoadingArticle = true
            article = await WikipediaService.shared.article(englishTitle: englishTitle)
            isLoadingArticle = false
        }
        #if DEBUG
        // Ekran görüntüsü için: `-screen photo` fotoğrafı tam ekran açar.
        if UserDefaults.standard.string(forKey: "screen") == "photo", !photos.isEmpty { viewerIndex = 0 }
        #endif
    }

    private func loadFacts(_ englishTitle: String?) async -> WikidataService.Facts? {
        guard let englishTitle else { return nil }
        return await WikidataService.shared.facts(wikipediaTitle: englishTitle)
    }

    private func loadSummary(_ englishTitle: String?) async -> WikipediaService.Summary? {
        guard let englishTitle else { return nil }
        return await WikipediaService.shared.summary(englishTitle: englishTitle)
    }
}

extension PresentationDetent {
    /// Yer penceresi: haritadan açılınca yarım ekran; listeden açılınca
    /// daha yüksek (ayrıntı okunur); en çok %90 (üstte harita hep görünür).
    static let placeHalf = PresentationDetent.fraction(0.5)
    static let placeTall = PresentationDetent.fraction(0.72)
    static let placeFull = PresentationDetent.fraction(0.9)

    /// Pencerenin ekranda kapladığı oran (harita kalan alanda ortalanır).
    var placeFraction: CGFloat {
        switch self {
        case .placeFull: 0.9
        case .placeTall: 0.72
        default: 0.5
        }
    }
}

extension View {
    /// Yer penceresinin Google Maps gibi davranışı: yarım ya da yüksek
    /// açılır, yukarı çekilince (ya da içi yukarı kaydırılınca) %90'a
    /// çıkar; üstteki harita görünür ve kullanılır.
    func placeSheetPresentation(detent: Binding<PresentationDetent>) -> some View {
        presentationDetents([.placeHalf, .placeTall, .placeFull], selection: detent)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .placeFull))
            .presentationContentInteraction(.resizes)
            .presentationCornerRadius(Theme.sheetRadius)
    }
}
