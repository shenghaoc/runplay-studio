import PhotosUI
import RunPlayCore
import SwiftUI
import UniformTypeIdentifiers

/// A photo on the route map: a small picture that opens the photo.
struct RoutePhotoMarkerView: View {
    let marker: RouteMapPhotoMarker
    let open: () -> Void
    let remove: () -> Void

    nonisolated static let side: CGFloat = 36

    var body: some View {
        Button(action: open) {
            Group {
                if let thumbnail = marker.thumbnail {
                    Image(decorative: thumbnail, scale: 2)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.regularMaterial)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.small))
            .overlay {
                RoundedRectangle(cornerRadius: AppDesign.Radius.small)
                    .stroke(.white, lineWidth: 2)
            }
            .shadow(radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint("Opens the photo")
        .accessibilityAction(named: "Remove Photo", remove)
        .help(label)
        .contextMenu {
            Button("Open Photo", action: open)
            Button("Remove Photo", role: .destructive, action: remove)
        }
    }

    private var label: String {
        studioLocalized("Photo at \(DisplayFormatter.formatDistanceKm(marker.distanceFromStartMeters))")
    }
}

/// The map's Photos menu: adds photos to the run from the Photos library or
/// from image files, and opens the ones it has.
///
/// The Photos picker runs outside the app and gives it only the chosen
/// photos, so the app asks for no access to the photo library.
struct RunPhotosControl: View {
    @Bindable var model: RunPhotosModel
    let workout: RunWorkout

    @State private var showsPhotosPicker = false
    @State private var showsFileImporter = false
    @State private var pickedItems: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button("Add from Photos…", systemImage: "photo.on.rectangle") { showsPhotosPicker = true }
            Button("Add Image Files…", systemImage: "folder") { showsFileImporter = true }
            if let first = model.markers.min(by: { $0.distanceFromStartMeters < $1.distanceFromStartMeters }) {
                Divider()
                Button("Show Photos", systemImage: "eye") {
                    Task { await model.openPreview(photoID: first.id) }
                }
            }
        } label: {
            Label {
                Text(title)
            } icon: {
                DecorativeMenuSymbol.image(systemName: "photo")
            }
            .font(AppDesign.Typography.compactMetric)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, AppDesign.Spacing.medium)
        .padding(.vertical, AppDesign.Spacing.small)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .disabled(model.isAdding)
        .help("Add photos to this run, or open the photos on its route")
        .accessibilityLabel("Photos")
        .accessibilityValue(studioLocalized("\(model.photos.count) photos on the route"))
        // The original representation: no transcoding, and the photo's own
        // capture time and GPS position, which place it on the route.
        .photosPicker(
            isPresented: $showsPhotosPicker,
            selection: $pickedItems,
            matching: .images,
            preferredItemEncoding: .current
        )
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            pickedItems = []
            Task { await model.add(await Self.loadData(of: items), to: workout) }
        }
        .fileImporter(
            isPresented: $showsFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task { await model.add(await Self.readFiles(urls), to: workout) }
        }
        .alert(
            model.notice?.title ?? "",
            isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
            presenting: model.notice
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { notice in
            Text(notice.message)
        }
    }

    private var title: String {
        model.photos.isEmpty ? studioLocalized("Photos") : studioLocalized("Photos (\(model.photos.count))")
    }

    /// The original data of each picked photo; nil for one that did not load.
    private static func loadData(of items: [PhotosPickerItem]) async -> [RunPhotosModel.Input] {
        var inputs: [RunPhotosModel.Input] = []
        for item in items {
            inputs.append(try? await item.loadTransferable(type: Data.self))
        }
        return inputs
    }

    /// The data of each chosen file, read off the main actor. The files are
    /// only read.
    @concurrent
    private static func readFiles(_ urls: [URL]) async -> [RunPhotosModel.Input] {
        urls.map { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }
    }
}
