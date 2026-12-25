import MapKit
import SwiftUI

/// Ana sayfa: Google Maps gibi çalışan Google haritası. Uzaktan bakınca
/// şehir pinleri; yaklaşınca kayıtlı yerler türlerinin renk ve simgesiyle
/// (müze mor, kafe kahverengi, tapınak kırmızı...). Sağ üstte harita
/// görünümü ve konumum (her haritada aynı); arama sağ alttaki büyüteçte.
/// Haritadaki herhangi bir yere (Google'ın restoran, müze, kafe... yerleri)
/// dokununca Google'ın puanı, yorumları ve fotoğraflarıyla penceresi açılır,
/// tek dokunuşla kaydedilir. Altta kayan panelde Gezilerim (çok şehirli
/// geziler, "Yeni gezi") / Koleksiyonlar ("Yeni koleksiyon").
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @Binding var path: [Route]
    /// Sağ alttaki büyüteç "Yer ekle"yi bu şehir için açar: haritanın ortasına en yakın şehir.
    @Binding var searchCity: String
    /// Uygulama genelindeki alt pencere ("Yeni gezi" buradan açılır).
    @Binding var sheet: AddSheet?

    @State private var mapFocus: MapFocus?
    /// Haritanın şu an gösterdiği alan (kaydırma bitince güncellenir).
    @State private var viewport: MapViewport?
    /// Paneldeki bölüm: 0 Gezilerim, 1 Koleksiyonlar.
    @State private var section = 0
    /// Alttaki panel: küçük (yalnızca sekmeler), içeriği kadar, büyük.
    @State private var panelStop = 1
    @State private var panelHeight: CGFloat = 300

    /// Alttan açılan yer penceresi: kayıtlı yer ya da Google'ın bir yeri.
    @State private var mapSheet: MapSheet?
    @State private var sheetDetent: PresentationDetent = .placeHalf
    /// Haritanın ekrandaki yüksekliği (yer penceresi yarısını kaplar).
    @State private var mapHeight: CGFloat = 800
    /// Listenin yüksekliği: panelin orta yüksekliği içeriği kadar olur
    /// (tek gezi varsa altta boşluk kalmaz).
    @State private var listHeight: CGFloat = 160
    @State private var showNewCollection = false
    @AppStorage(PinStyle.storageKey) private var pinStyle = PinStyle.icon
    @ObservedObject private var pinPhotos = PinPhotos.shared

    private enum MapSheet: Identifiable, Equatable {
        case saved(UUID)
        case google(GooglePlaceRef)

        var id: String {
            switch self {
            case .saved(let id): id.uuidString
            case .google(let place): place.id
            }
        }
    }

    /// Açık penceredeki kayıtlı yer (pini büyük görünür).
    private var sheetPlaceID: UUID? {
        if case .saved(let id) = mapSheet { return id }
        return nil
    }

    private var zoom: Float { viewport?.zoom ?? 2 }
    /// Bu yakınlıktan sonra şehir pinleri yerine yerler görünür.
    private var isZoomedIn: Bool { zoom > 7.5 }
    /// Az yer görünüyorsa ya da yakındaysak pinlerin adları da yazılır.
    private var showsTitles: Bool { zoom >= 13.5 || visiblePlaces.count <= 20 }

    /// Görünen bölgedeki (ve kenarındaki) kayıtlı yerler.
    private var visiblePlaces: [Place] {
        var list = store.places
        if let region = viewport?.region {
            list = list.filter {
                abs($0.latitude - region.center.latitude) < region.span.latitudeDelta
                    && abs($0.longitude - region.center.longitude) < region.span.longitudeDelta
            }
        }
        return Array(list.prefix(300))
    }

    var body: some View {
        ZStack(alignment: .top) {
            map

            HStack(alignment: .top) {
                Spacer()
                MapControls(focus: $mapFocus)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            // Panel tam ekrandayken saatin olduğu üst şerit de beyaz.
            if panelStop == panelStops.count - 1 {
                Color.white.ignoresSafeArea(edges: .top).frame(height: 0)
            }
        }
        .slidingPanel(stops: panelStops, selection: $panelStop, onSettle: { panelHeight = $0 }) {
            PanelTabs(titles: ["Gezilerim", "Koleksiyonlar"], selection: $section)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        } content: {
            panelList
        }
        .task {
            centerOnCities()
            pinPhotos.load(store.cities.compactMap(\.coverPlace))
            await openLaunchScreen()
        }
        .onChange(of: store.cities.map(\.name)) {
            if !isZoomedIn { centerOnCities() }
            pinPhotos.load(store.cities.compactMap(\.coverPlace))
        }
        .onChange(of: isZoomedIn) { _, zoomedIn in
            withAnimation(.snappy) { panelStop = zoomedIn ? 0 : 1 }
        }
        .onChange(of: pinStyle) { loadPinPhotos() }
        .sheet(item: $mapSheet) { shown in
            Group {
                switch shown {
                case .saved(let id):
                    PlaceSheet(placeID: id)
                case .google(let place):
                    GooglePlaceSheet(place: place) { saved in select(saved) }
                }
            }
            .placeSheetPresentation(detent: $sheetDetent)
        }
        .sheet(isPresented: $showNewCollection) {
            CollectionEditor { id in
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    path.append(.collection(id))
                }
            }
        }
    }

    // MARK: - Harita

    private var map: some View {
        // Harita alttaki panelin ya da yer penceresinin üstünde, görünen
        // alanın ortasında dursun.
        GoogleMap(focus: $mapFocus, markers: markers,
                  padding: EdgeInsets(top: 0, leading: 0,
                                      bottom: mapSheet != nil ? mapHeight * sheetDetent.placeFraction - 30 : panelHeight,
                                      trailing: 0),
                  onPlaceTap: { id, name, coordinate in showGooglePlace(id: id, name: name, coordinate: coordinate) },
                  onMapTap: {
                      // Yer penceresi uzunken haritaya dokununca pencere yarıya iner.
                      if mapSheet != nil, sheetDetent != .placeHalf { sheetDetent = .placeHalf }
                  },
                  onCameraIdle: { shown in
                      viewport = shown
                      searchCity = nearestCity
                      loadPinPhotos()
                  })
            .ignoresSafeArea()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { mapHeight = $0 }
    }

    /// Yakından kayıtlı yerler (Ayarlar'a göre simge ya da fotoğraf),
    /// uzaktan şehirler.
    private var markers: [GoogleMap.Marker] {
        guard isZoomedIn else {
            return store.cities.map { city in
                let photo = city.coverPlace.flatMap { pinPhotos.image(for: $0) }
                return GoogleMap.Marker(id: "city-\(city.name)", coordinate: city.coordinate,
                                        key: "\(city.name)|\(city.placeCount)|\(city.hasTrip)|\(photo.map { "\($0.hash)" } ?? "-")",
                                        anchorsBottom: true, onTap: { open(city) }) {
                    CityPin(city: city, photo: photo).padding(6)
                }
            }
        }
        let titles = showsTitles
        return visiblePlaces.map { place in
            let selected = sheetPlaceID == place.id
            return GoogleMap.Marker.place(place, size: selected ? 42 : 32,
                                          photo: pinStyle == .photo ? pinPhotos.image(for: place) : nil,
                                          showsTitle: titles || selected, zIndex: selected ? 1 : 0) { select(place) }
        }
    }

    /// Şehir pini: şehrin geçtiği ilk gezinin planı; gezide değilse harita
    /// şehre yaklaşır (kayıtlı yerleri görünür).
    private func open(_ city: AppStore.CitySummary) {
        if let ref = store.stops(in: city.name).first {
            path.append(.plan(ref.id))
        } else {
            mapFocus = .point(city.coordinate, zoom: 12, animated: true)
        }
    }

    /// Fotoğraflı pin seçiliyse görünen yerlerin fotoğrafları.
    private func loadPinPhotos() {
        guard pinStyle == .photo, isZoomedIn else { return }
        pinPhotos.load(visiblePlaces)
    }

    // MARK: - Alt bölüm

    /// Panelin yükseklikleri: küçük (yalnızca tutamak ve sekmeler; altında
    /// sekme çubuğu), içeriği kadar (en çok yarım ekran), tam ekran.
    private var panelStops: [PanelStop] {
        let collapsed = Self.panelTop + RootView.tabBarHeight
        let fitting = min(Self.panelTop + listHeight + RootView.tabBarHeight, mapHeight * 0.5)
        return [.height(collapsed), .height(max(fitting, collapsed + 1)), .belowTop(0)]
    }

    /// Tutamak (27) ve sekmeler (48 + 12 boşluk).
    private static let panelTop: CGFloat = 87

    private var panelList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if section == 0 {
                ForEach(store.journeys) { journey in
                    Button { path.append(.journey(journey.id)) } label: { journeyRow(journey) }
                        .buttonStyle(.plain)
                }
                Button { sheet = .newTrip } label: {
                    addRow("Yeni gezi", subtitle: "Şehirleri seç, sırayla planla")
                }
                .buttonStyle(.plain)
            } else {
                ForEach(store.collections) { collection in
                    Button { path.append(.collection(collection.id)) } label: { collectionRow(collection) }
                        .buttonStyle(.plain)
                    Divider().padding(.leading, 70)
                }
                Button { showNewCollection = true } label: {
                    addRow("Yeni koleksiyon", subtitle: "Ülke, şehir ve yerleri bir arada topla")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        // Alttaki sekme çubuğu son satırı örtmesin.
        .padding(.bottom, RootView.tabBarHeight + 50)
    }

    /// Gezi kartı (Polarsteps'in gezi kartları gibi, 2026-12-25): ilk
    /// şehrin büyük fotoğrafı, sol üstte ülkelerin bayrakları, altta ad ve
    /// gün · şehir · yer sayıları.
    private func journeyRow(_ journey: Journey) -> some View {
        let first = journey.stops.first
        let days = store.days(of: journey).reduce(0, +)
        let planned = journey.stops.reduce(0) { $0 + store.trip(stop: $1.id).placeIDs.count }
        var flags: [String] = []
        for stop in journey.stops {
            guard let flag = stop.flag, !flags.contains(flag) else { continue }
            flags.append(flag)
        }
        return CityPhoto(name: first?.city ?? "", englishTitle: first?.englishTitle,
                         cover: store.cities.first { $0.name == first?.city }?.coverPlace)
            .frame(height: 150)
            .frame(maxWidth: .infinity)
            .overlay {
                LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(journey.name).font(Theme.font(24, .bold)).lineLimit(1)
                    HStack(spacing: 18) {
                        tripStat(days, "GÜN")
                        if journey.stops.count > 1 { tripStat(journey.stops.count, "ŞEHİR") }
                        tripStat(planned, "YER")
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 3)
                .padding(14)
            }
            .overlay(alignment: .topLeading) {
                if !flags.isEmpty {
                    HStack(spacing: -4) {
                        ForEach(flags.prefix(4), id: \.self) { flag in
                            Text(flag)
                                .font(.system(size: 13))
                                .frame(width: 24, height: 24)
                                .background(.white, in: Circle())
                        }
                    }
                    .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    private func tripStat(_ value: Int, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "\(value)").font(Theme.font(16, .bold)).monospacedDigit()
            Text(label).font(Theme.font(10, .semibold)).tracking(0.6).opacity(0.85)
        }
    }

    private func collectionRow(_ collection: PlaceCollection) -> some View {
        HStack(spacing: 14) {
            CollectionStack(collection: collection, size: 56)
                .overlay(alignment: .bottomTrailing) {
                    Text(collection.emoji)
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                        .background(.white, in: Circle())
                        .offset(x: 4, y: 4)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(collection.name).font(Theme.font(17, .semibold)).lineLimit(1)
                Text("\(collection.items.count) öğe")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func addRow(_ title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 56, height: 56)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.font(17, .semibold))
                Text(subtitle).font(Theme.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    // MARK: - İşlemler

    /// Yerin penceresini açar; harita o yere ve yanındaki yerlere yakınlaşır.
    private func select(_ place: Place) {
        sheetDetent = .placeHalf
        mapSheet = .saved(place.id)
        mapFocus = .region(MKCoordinateRegion(focusing: place, among: store.places(in: place.city)))
    }

    /// Haritada Google'ın bir yerine (restoran, müze, istasyon...) dokunuldu:
    /// kayıtlıysa kendi penceresi, değilse Google'ın bilgileriyle pencere.
    private func showGooglePlace(id: String, name: String, coordinate: CLLocationCoordinate2D) {
        let name = name.replacingOccurrences(of: "\n", with: " ")
        if let saved = store.savedPlace(googleID: id, named: name, near: coordinate) {
            select(saved)
            return
        }
        sheetDetent = .placeHalf
        mapSheet = .google(GooglePlaceRef(id: id, name: name, coordinate: coordinate))
    }

    /// Büyüteç "Yer ekle"yi hangi şehir için açsın: haritanın ortasına en yakın şehir.
    private var nearestCity: String {
        let cities = store.cities
        guard isZoomedIn, let center = viewport?.region.center else { return cities.first?.name ?? "Tokyo" }
        let here = CLLocation(latitude: center.latitude, longitude: center.longitude)
        return cities.min {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: here)
                < CLLocation(latitude: $1.latitude, longitude: $1.longitude).distance(from: here)
        }?.name ?? "Tokyo"
    }

    /// Dünya haritasını kayıtlı şehirlerin ortasına (en uzak şehirlerin
    /// arasına) çevirir. Google haritası telefonda 2'den uzağa açılmıyor;
    /// İstanbul ile Tokyo gibi uzak şehirlerin adları kenarda kalabilir.
    private func centerOnCities() {
        let cities = store.cities
        guard !cities.isEmpty else { return }
        let latitudes = cities.map(\.latitude), longitudes = cities.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (latitudes.min()! + latitudes.max()!) / 2,
                                            longitude: (longitudes.min()! + longitudes.max()!) / 2)
        mapFocus = .point(center, zoom: 2, animated: false)
    }

    /// Yalnızca geliştirme sürümünde: `-screen map` ilk şehre yaklaşır,
    /// `-screen sheet` ayrıca ilk yerin penceresini açar (ekran görüntüleri için).
    private func openLaunchScreen() async {
        #if DEBUG
        let screen = UserDefaults.standard.string(forKey: "screen")
        if screen == "collections" || screen == "newCollection" { section = 1 }
        if screen == "newCollection" { showNewCollection = true }
        if screen == "layers" { panelStop = 0 }
        if screen == "homeFull" { panelStop = 2 }
        if screen == "homeSmall" { panelStop = 0 }
        // `googlePlace`: Shibuya'da bir restoranın Google penceresi (puan,
        // fotoğraflar); `googleTall` aynısı uzun (saatler, yorumlar).
        if screen == "googlePlace" || screen == "googleTall" {
            let shibuya = CLLocationCoordinate2D(latitude: 35.6595, longitude: 139.7005)
            mapFocus = .point(shibuya, zoom: 16.5, animated: false)
            guard let found = await GooglePlaces.shared.search("Ichiran Shibuya", near: shibuya).first else { return }
            sheetDetent = .placeHalf
            mapSheet = .google(GooglePlaceRef(id: found.id, name: found.name, coordinate: found.coordinate))
            if screen == "googleTall" {
                try? await Task.sleep(for: .seconds(1.5))
                sheetDetent = .placeTall
            }
            return
        }
        guard screen == "map" || screen == "sheet",
              let city = store.cities.first(where: { $0.name == "Tokyo" }) ?? store.cities.first,
              let region = MKCoordinateRegion(fitting: store.places(in: city.name).map(\.coordinate))
        else { return }
        mapFocus = .region(region, animated: false)
        if screen == "sheet", let place = store.places(in: city.name).first {
            try? await Task.sleep(for: .seconds(1))
            select(place)
        }
        #endif
    }
}

/// Dünya haritasında şehir pini: fotoğraf + ad + yer sayısı; gezisi olan
/// şehir siyah. Resme çevrilip haritaya konur (fotoğraf önceden indirilir).
private struct CityPin: View {
    let city: AppStore.CitySummary
    var photo: UIImage?

    var body: some View {
        HStack(spacing: 6) {
            if let photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
            }
            Text(city.placeCount > 0 ? "\(city.name) · \(city.placeCount)" : city.name)
                .font(Theme.font(13, .semibold))
        }
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .foregroundStyle(city.hasTrip ? .white : Theme.ink)
        .background(city.hasTrip ? Theme.ink : .white, in: Capsule())
        .softShadow()
    }
}
