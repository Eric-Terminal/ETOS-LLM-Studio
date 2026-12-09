// ============================================================================
// BackgroundPickerView.swift
// ============================================================================
// BackgroundPickerView 界面 (iOS)
// - 负责聊天背景的选择、导入、双端比例（手机 / 手表）独立取景裁切与删除
// - 保存完整正方向原图与归一化双比例裁切参数，切换比例或同步至手表均不丢失取景数据
// ============================================================================

import SwiftUI
import ETOSCore
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import CoreTransferable
import AVFoundation

struct BackgroundPickerView: View {
    let allBackgrounds: [String]
    @Binding var selectedBackground: String

    private struct PendingBackgroundCropSession: Identifiable {
        let id = UUID()
        let sourceImage: UIImage
        /// 为 `nil` 表示导入新图片；非 `nil` 表示重新调整已有背景图的双比例裁切参数。
        let existingFilename: String?
        let existingRecord: BackgroundImageCropRecord?
    }

    @State private var backgrounds: [String] = []
    @State private var phoneCropsByFilename: [String: NormalizedBackgroundCrop] = [:]
    @State private var selectedItem: PhotosPickerItem?
    @State private var isShowingPhotoPicker = false
    @State private var pendingCropSession: PendingBackgroundCropSession?
    @State private var isSaving = false
    @State private var saveErrorMessage: String?
    @State private var deleteCandidate: String?
    @State private var isShowingDeleteConfirmation = false
    @State private var deleteErrorMessage: String?
    @ObservedObject private var appConfig = AppConfigStore.shared

    private let gridSpacing: CGFloat = 16
    private let gridPadding: CGFloat = 16

    private var selectedCropTarget: BackgroundCropTarget {
        get { BackgroundCropTarget(rawValue: appConfig.backgroundCropTarget) ?? .phone }
        nonmutating set { appConfig.backgroundCropTarget = newValue.rawValue }
    }

    var body: some View {
        contentView
            .navigationTitle(NSLocalizedString("选择背景", comment: ""))
            .guideSettingsPageContext(
                id: "settings-background-picker",
                title: NSLocalizedString("选择背景", comment: "背景选择向导上下文标题"),
                documents: [GuideDocumentReference(id: "settings-display", title: "Display Settings")],
                isActive: !isShowingPhotoPicker && pendingCropSession == nil,
                settings: backgroundGuideSettings
            )
            .toolbar { addBackgroundToolbar }
            .photosPicker(isPresented: $isShowingPhotoPicker, selection: $selectedItem, matching: .any(of: [.images, .videos]))
            .onChange(of: selectedItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    await prepareBackground(from: newItem)
                }
            }
            .onChange(of: appConfig.backgroundCropConfigurations) { _, newValue in
                refreshPhoneCropSnapshots(rawConfiguration: newValue)
            }
            .onReceive(NotificationCenter.default.publisher(for: .syncBackgroundsUpdated)) { _ in
                Task {
                    await reloadBackgroundList()
                }
            }
            .alert(NSLocalizedString("无法保存背景", comment: ""), isPresented: saveErrorAlertPresentedBinding) {
                Button(NSLocalizedString("确定", comment: ""), role: .cancel) {}
            } message: {
                Text(saveErrorMessage ?? "")
            }
            .alert(NSLocalizedString("删除背景", comment: ""), isPresented: $isShowingDeleteConfirmation, presenting: deleteCandidate) { name in
                Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                    deleteCandidate = nil
                    Task {
                        await deleteBackground(named: name)
                    }
                }
                Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                    deleteCandidate = nil
                }
            } message: { _ in
                Text(NSLocalizedString("确定删除这张背景吗？", comment: ""))
            }
            .alert(NSLocalizedString("无法删除背景", comment: ""), isPresented: deleteErrorAlertPresentedBinding) {
                Button(NSLocalizedString("确定", comment: ""), role: .cancel) {}
            } message: {
                Text(deleteErrorMessage ?? "")
            }
            .task {
                refreshPhoneCropSnapshots(rawConfiguration: appConfig.backgroundCropConfigurations)
                await reloadBackgroundList(useFallbackWhenEmpty: true)
            }
    }

    private var backgroundGuideSettings: [GuidePageSetting] {
        let available = backgrounds.isEmpty ? allBackgrounds : backgrounds
        return [
            .readOnly(
                "available_backgrounds",
                label: NSLocalizedString("可用背景", comment: "背景选择向导字段"),
                value: { .array(available.map(JSONValue.string)) }
            ),
            .string(
                "selected_background",
                label: NSLocalizedString("当前背景", comment: "背景选择向导字段"),
                allowedValues: available,
                allowsEmpty: false,
                get: { selectedBackground },
                set: { selectedBackground = $0 }
            )
        ]
    }

    private var contentView: some View {
        GeometryReader { proxy in
            let previewAspectRatio = BackgroundCropTarget.phone.aspectRatio(in: proxy.size)
            let availableWidth = proxy.size.width - gridPadding * 2
            let itemWidth = max((availableWidth - gridSpacing) / 2, 0)
            let itemHeight = itemWidth / previewAspectRatio
            let itemSize = CGSize(width: itemWidth, height: itemHeight)
            let columns = [
                GridItem(.fixed(itemWidth), spacing: gridSpacing),
                GridItem(.fixed(itemWidth), spacing: gridSpacing)
            ]

            ScrollView {
                LazyVGrid(columns: columns, spacing: gridSpacing) {
                    ForEach(backgrounds, id: \.self) { name in
                        Button {
                            selectedBackground = name
                        } label: {
                            FileImage(
                                filename: name,
                                itemSize: itemSize,
                                crop: phoneCropsByFilename[name]
                            )
                            .aspectRatio(previewAspectRatio, contentMode: .fill)
                            .frame(width: itemWidth, height: itemHeight)
                            .clipped()
                            .overlay {
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(selectedBackground == name ? Color.accentColor : .clear, lineWidth: 4)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !ConfigLoader.isVideoBackgroundFile(name) {
                                Button {
                                    Task {
                                        await prepareExistingBackgroundCrop(named: name)
                                    }
                                } label: {
                                    Label(NSLocalizedString("裁切", comment: ""), systemImage: "crop")
                                }
                                .disabled(isSaving)
                            }
                            Button(role: .destructive) {
                                deleteCandidate = name
                                isShowingDeleteConfirmation = true
                            } label: {
                                Label(NSLocalizedString("删除", comment: ""), systemImage: "trash")
                            }
                            .disabled(isSaving)
                        }
                    }
                }
                .padding(.horizontal, gridPadding)
                .padding(.vertical, gridPadding)
            }
            .sheet(item: $pendingCropSession, onDismiss: {
                selectedItem = nil
            }) { session in
                BackgroundCropEditorView(
                    sourceImage: session.sourceImage,
                    initialTarget: selectedCropTarget,
                    viewportSize: proxy.size,
                    existingRecord: session.existingRecord,
                    onCancel: {
                        pendingCropSession = nil
                        selectedItem = nil
                    },
                    onConfirm: { cropRecord, activeTarget in
                        selectedCropTarget = activeTarget
                        pendingCropSession = nil
                        if let existingFilename = session.existingFilename {
                            Task {
                                await saveExistingBackgroundCrop(
                                    filename: existingFilename,
                                    cropRecord: cropRecord
                                )
                            }
                        } else {
                            Task {
                                await saveNewBackground(
                                    sourceImage: session.sourceImage,
                                    cropRecord: cropRecord
                                )
                            }
                        }
                    }
                )
            }
        }
    }

    @ToolbarContentBuilder
    private var addBackgroundToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            Button {
                isShowingPhotoPicker = true
            } label: {
                Image(systemName: "plus")
            }
            .disabled(isSaving)
        }
    }

    private var saveErrorAlertPresentedBinding: Binding<Bool> {
        Binding(
            get: { saveErrorMessage != nil },
            set: { newValue in
                if !newValue {
                    saveErrorMessage = nil
                }
            }
        )
    }

    private var deleteErrorAlertPresentedBinding: Binding<Bool> {
        Binding(
            get: { deleteErrorMessage != nil },
            set: { newValue in
                if !newValue {
                    deleteErrorMessage = nil
                }
            }
        )
    }

    private func reloadBackgroundList(useFallbackWhenEmpty: Bool = false) async {
        let loaded = await Task.detached(priority: .utility) {
            ConfigLoader.loadBackgroundImages()
        }.value
        await MainActor.run {
            backgrounds = (useFallbackWhenEmpty && loaded.isEmpty) ? allBackgrounds : loaded
        }
    }

    private func refreshPhoneCropSnapshots(rawConfiguration: String) {
        Task {
            let crops = await Task.detached(priority: .utility) {
                BackgroundImageCropConfigurationStore.activeRecords(from: rawConfiguration)
                    .compactMapValues { $0.phone }
            }.value
            await MainActor.run {
                phoneCropsByFilename = crops
            }
        }
    }

    private func prepareBackground(from item: PhotosPickerItem) async {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) }) {
            await saveBackgroundVideo(from: item)
        } else {
            await prepareCropImage(from: item)
        }
    }

    private func prepareCropImage(from item: PhotosPickerItem) async {
        await MainActor.run {
            isSaving = true
        }
        defer {
            Task { @MainActor in
                isSaving = false
            }
        }

        guard let data = try? await item.loadTransferable(type: Data.self) else {
            showSaveError(NSLocalizedString("无法读取图片数据。", comment: ""))
            return
        }
        let normalized = await Task.detached(priority: .userInitiated) {
            UIImage(data: data)?.normalizedForBackgroundEditing()
        }.value
        guard let normalized else {
            showSaveError(NSLocalizedString("无法解析图片。", comment: ""))
            return
        }

        await MainActor.run {
            pendingCropSession = PendingBackgroundCropSession(
                sourceImage: normalized,
                existingFilename: nil,
                existingRecord: nil
            )
        }
    }

    private func prepareExistingBackgroundCrop(named filename: String) async {
        guard !ConfigLoader.isVideoBackgroundFile(filename) else { return }
        await MainActor.run {
            isSaving = true
        }
        defer {
            Task { @MainActor in
                isSaving = false
            }
        }

        let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(filename)
        let original = await DisplayImageLoader.shared.original(at: url)
        let normalized = await Task.detached(priority: .userInitiated) {
            original?.normalizedForBackgroundEditing()
        }.value
        guard let normalized else {
            showSaveError(NSLocalizedString("无法解析图片。", comment: ""))
            return
        }

        await MainActor.run {
            let existingRecord = BackgroundImageCropConfigurationStore.record(for: filename, store: appConfig)
            pendingCropSession = PendingBackgroundCropSession(
                sourceImage: normalized,
                existingFilename: filename,
                existingRecord: existingRecord
            )
        }
    }

    private func saveNewBackground(
        sourceImage: UIImage,
        cropRecord: BackgroundImageCropRecord
    ) async {
        await MainActor.run {
            isSaving = true
        }
        defer {
            Task { @MainActor in
                isSaving = false
            }
        }

        let encodedResult = await Task.detached(priority: .userInitiated) { () -> Result<String, Error> in
            let normalized = sourceImage.normalizedForBackgroundEditing()
            guard let jpegData = normalized.jpegData(compressionQuality: 0.92) else {
                return .failure(BackgroundWriteError.invalidImageEncoding)
            }
            ConfigLoader.setupBackgroundsDirectory()
            let filename = "background-\(UUID().uuidString).jpg"
            let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(filename)
            do {
                try jpegData.write(to: url, options: [.atomic])
                return .success(filename)
            } catch {
                return .failure(error)
            }
        }.value

        let filename: String
        switch encodedResult {
        case .success(let savedName):
            filename = savedName
        case .failure(let error as BackgroundWriteError):
            showSaveError(error.localizedMessage)
            return
        case .failure(let error):
            showSaveError(String(format: NSLocalizedString("保存失败：%@", comment: ""), error.localizedDescription))
            return
        }

        let updatedList = await Task.detached(priority: .utility) {
            ConfigLoader.loadBackgroundImages()
        }.value

        await MainActor.run {
            BackgroundImageCropConfigurationStore.saveRecord(cropRecord, for: filename, store: appConfig)
            refreshPhoneCropSnapshots(rawConfiguration: appConfig.backgroundCropConfigurations)
            selectedBackground = filename
            backgrounds = updatedList
            NotificationCenter.default.post(name: .syncBackgroundsUpdated, object: nil)
            selectedItem = nil
        }
    }

    private func saveExistingBackgroundCrop(
        filename: String,
        cropRecord: BackgroundImageCropRecord
    ) async {
        let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(filename)
        let exists = await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: url.path)
        }.value
        guard exists else {
            showSaveError(NSLocalizedString("无法读取图片数据。", comment: ""))
            return
        }

        await MainActor.run {
            BackgroundImageCropConfigurationStore.saveRecord(cropRecord, for: filename, store: appConfig)
            refreshPhoneCropSnapshots(rawConfiguration: appConfig.backgroundCropConfigurations)
            selectedItem = nil
        }
    }

    private func saveBackgroundVideo(from item: PhotosPickerItem) async {
        await MainActor.run {
            isSaving = true
        }
        defer {
            Task { @MainActor in
                isSaving = false
            }
        }

        guard let video = try? await item.loadTransferable(type: PickedBackgroundVideo.self) else {
            showSaveError(NSLocalizedString("无法读取视频数据。", comment: ""))
            return
        }
        defer { try? FileManager.default.removeItem(at: video.url) }

        let fileExtension = video.url.pathExtension.lowercased()
        guard ConfigLoader.supportedBackgroundVideoExtensions.contains(fileExtension) else {
            showSaveError(NSLocalizedString("不支持的视频格式。", comment: ""))
            return
        }

        let copyResult = await Task.detached(priority: .userInitiated) { () -> Result<(String, [String]), Error> in
            ConfigLoader.setupBackgroundsDirectory()
            let filename = "background-\(UUID().uuidString).\(fileExtension)"
            let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(filename)
            do {
                try FileManager.default.copyItem(at: video.url, to: url)
                return .success((filename, ConfigLoader.loadBackgroundImages()))
            } catch {
                return .failure(error)
            }
        }.value

        switch copyResult {
        case .success(let (filename, updatedList)):
            await MainActor.run {
                pendingCropSession = nil
                selectedBackground = filename
                backgrounds = updatedList
                NotificationCenter.default.post(name: .syncBackgroundsUpdated, object: nil)
                selectedItem = nil
            }
        case .failure(let error):
            showSaveError(String(format: NSLocalizedString("保存失败：%@", comment: ""), error.localizedDescription))
        }
    }

    private func deleteBackground(named name: String) async {
        let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(name)
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            await MainActor.run {
                deleteErrorMessage = String(format: NSLocalizedString("删除失败：%@", comment: ""), error.localizedDescription)
            }
            return
        }

        let updated = await Task.detached(priority: .utility) {
            ConfigLoader.loadBackgroundImages()
        }.value

        await MainActor.run {
            BackgroundImageCropConfigurationStore.markRemoved(for: name, store: appConfig)
            refreshPhoneCropSnapshots(rawConfiguration: appConfig.backgroundCropConfigurations)
            backgrounds = updated
            if !updated.contains(selectedBackground) {
                selectedBackground = updated.first ?? ""
            }
            NotificationCenter.default.post(name: .syncBackgroundsUpdated, object: nil)
        }
    }

    @MainActor
    private func showSaveError(_ message: String) {
        saveErrorMessage = message
        pendingCropSession = nil
        selectedItem = nil
    }
}

private enum BackgroundWriteError: Error {
    case invalidImageEncoding

    var localizedMessage: String {
        switch self {
        case .invalidImageEncoding:
            return NSLocalizedString("无法处理图片格式。", comment: "")
        }
    }
}

enum BackgroundCropTarget: String, CaseIterable, Identifiable, Sendable {
    case phone
    case watch

    var id: String { rawValue }

    var role: BackgroundCropTargetRole {
        switch self {
        case .phone:
            return .phone
        case .watch:
            return .watch
        }
    }

    var title: String {
        switch self {
        case .phone:
            return NSLocalizedString("手机比例", comment: "")
        case .watch:
            return NSLocalizedString("手表比例", comment: "")
        }
    }

    func aspectRatio(in viewportSize: CGSize) -> CGFloat {
        switch self {
        case .phone:
            return max(viewportSize.width, 1) / max(viewportSize.height, 1)
        case .watch:
            return CGFloat(NormalizedBackgroundCrop.watchDefaultAspectRatio)
        }
    }
}

/// 裁切编辑器的双比例独立草稿状态。
/// - 手机比例与手表比例各自持有独立的归一化缩放和偏移，来回切换不会互相覆盖或夹断。
struct BackgroundCropDraftState: Equatable, Sendable {
    var selectedTarget: BackgroundCropTarget
    var phone: NormalizedBackgroundCrop
    var watch: NormalizedBackgroundCrop

    init(
        initialTarget: BackgroundCropTarget,
        viewportSize: CGSize,
        existingRecord: BackgroundImageCropRecord? = nil
    ) {
        let phoneAspect = Double(BackgroundCropTarget.phone.aspectRatio(in: viewportSize))
        let watchAspect = Double(BackgroundCropTarget.watch.aspectRatio(in: viewportSize))
        self.selectedTarget = initialTarget

        if let existingPhone = existingRecord?.phone {
            self.phone = existingPhone.withAspectRatio(phoneAspect)
        } else {
            self.phone = NormalizedBackgroundCrop(aspectRatio: phoneAspect)
        }

        if let existingWatch = existingRecord?.watch {
            self.watch = existingWatch.withAspectRatio(watchAspect)
        } else {
            self.watch = NormalizedBackgroundCrop(aspectRatio: watchAspect)
        }
    }

    subscript(target: BackgroundCropTarget) -> NormalizedBackgroundCrop {
        get {
            switch target {
            case .phone:
                return phone
            case .watch:
                return watch
            }
        }
        set {
            switch target {
            case .phone:
                phone = newValue
            case .watch:
                watch = newValue
            }
        }
    }

    var activeCrop: NormalizedBackgroundCrop {
        get { self[selectedTarget] }
        set { self[selectedTarget] = newValue }
    }

    /// 折叠屏展开或分屏变化时仅更新手机取景比例，保留已调好的归一化位置且不影响手表比例。
    mutating func updateViewportSize(_ viewportSize: CGSize) {
        let phoneAspect = Double(BackgroundCropTarget.phone.aspectRatio(in: viewportSize))
        phone = phone.withAspectRatio(phoneAspect)
    }

    /// 仅重置当前正在编辑的比例的位置与缩放，保留另一比例的取景结果。
    mutating func resetSelectedTarget() {
        activeCrop = activeCrop.resettingPlacement()
    }

    func makeRecord(updatedAt: TimeInterval = Date().timeIntervalSince1970) -> BackgroundImageCropRecord {
        BackgroundImageCropRecord(phone: phone, watch: watch, updatedAt: updatedAt)
    }
}

private struct BackgroundCropEditorView: View {
    let sourceImage: UIImage
    let viewportSize: CGSize
    let onCancel: () -> Void
    let onConfirm: (BackgroundImageCropRecord, BackgroundCropTarget) -> Void
    @Environment(\.colorScheme) private var colorScheme

    @State private var draft: BackgroundCropDraftState
    @State private var guideViewportSize: CGSize
    @GestureState private var dragTranslation: CGSize = .zero
    @GestureState private var pinchScale: CGFloat = 1

    init(
        sourceImage: UIImage,
        initialTarget: BackgroundCropTarget,
        viewportSize: CGSize,
        existingRecord: BackgroundImageCropRecord?,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (BackgroundImageCropRecord, BackgroundCropTarget) -> Void
    ) {
        self.sourceImage = sourceImage
        self.viewportSize = viewportSize
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _draft = State(
            initialValue: BackgroundCropDraftState(
                initialTarget: initialTarget,
                viewportSize: viewportSize,
                existingRecord: existingRecord
            )
        )
        _guideViewportSize = State(initialValue: viewportSize)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker(NSLocalizedString("裁切比例", comment: ""), selection: $draft.selectedTarget) {
                    ForEach(BackgroundCropTarget.allCases) { target in
                        Text(target.title).tag(target)
                    }
                }
                .pickerStyle(.segmented)
                .tint(.blue)
                .padding(.horizontal)

                HStack {
                    Text(NSLocalizedString("拖动和缩放以调整取景范围", comment: ""))
                        .etFont(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(NSLocalizedString("重置位置与缩放", comment: "")) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            draft.resetSelectedTarget()
                        }
                    }
                    .etFont(.footnote)
                    .disabled(isActiveCropDefaultPlacement)
                }
                .padding(.horizontal)

                GeometryReader { proxy in
                    let canvasSize = proxy.size
                    let targetAspect = draft.selectedTarget.aspectRatio(in: viewportSize)
                    let cropRect = cropRect(in: canvasSize, aspectRatio: targetAspect)
                    let zoomedCrop = draft.activeCrop.applyingZoomMultiplier(Double(pinchScale))
                    let zoomedUnit = zoomedCrop.unitRect(for: sourceImage.size)
                    let renderedSize = CGSize(
                        width: cropRect.width / max(zoomedUnit.width, 0.0001),
                        height: cropRect.height / max(zoomedUnit.height, 0.0001)
                    )
                    let effectiveCrop = zoomedCrop.moved(
                        by: dragTranslation,
                        displayedImageSize: renderedSize,
                        sourceSize: sourceImage.size
                    )
                    let effectiveUnit = effectiveCrop.unitRect(for: sourceImage.size)

                    ZStack {
                        cropCanvasBackground
                            .ignoresSafeArea()

                        Image(uiImage: sourceImage)
                            .resizable()
                            .frame(width: renderedSize.width, height: renderedSize.height)
                            .position(
                                x: cropRect.midX + (0.5 - effectiveUnit.midX) * renderedSize.width,
                                y: cropRect.midY + (0.5 - effectiveUnit.midY) * renderedSize.height
                            )
                            .gesture(editingGesture(cropRect: cropRect))
                            .simultaneousGesture(
                                TapGesture(count: 2)
                                    .onEnded {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            draft.resetSelectedTarget()
                                        }
                                    }
                            )

                        cropOverlay(canvasSize: canvasSize, cropRect: cropRect)
                            .allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                    .drawingGroup()
                    .compositingGroup()
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(NSLocalizedString("取消", comment: ""), action: onCancel)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(NSLocalizedString("保存", comment: "")) {
                                onConfirm(draft.makeRecord(), draft.selectedTarget)
                            }
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("裁切背景", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .background(editorPageBackground.ignoresSafeArea())
            .guideSettingsPageContext(
                id: "settings-background-crop",
                title: NSLocalizedString("裁切背景", comment: "背景裁切向导标题"),
                documents: [GuideDocumentReference(id: "settings-display", title: "Display Settings")],
                settings: [
                    .readOnly("crop_target", label: NSLocalizedString("裁切比例", comment: ""), value: {
                        .string(draft.selectedTarget.rawValue)
                    }),
                    .readOnly("phone_crop", label: NSLocalizedString("手机比例", comment: ""), value: {
                        Self.guideJSONValue(for: draft.phone)
                    }),
                    .readOnly("watch_crop", label: NSLocalizedString("手表比例", comment: ""), value: {
                        Self.guideJSONValue(for: draft.watch)
                    }),
                    .readOnly("preview_size", label: NSLocalizedString("预览", comment: ""), value: {
                        .dictionary([
                            "width": .double(Double(guideViewportSize.width)),
                            "height": .double(Double(guideViewportSize.height))
                        ])
                    }),
                    .readOnly("requires_native_save", label: NSLocalizedString("guide.background.crop.draft", value: "Unsaved crop; use Save to apply", comment: "裁切草稿须原生保存"), value: {
                        .bool(true)
                    })
                ]
            )
            .onChange(of: viewportSize) { _, newSize in
                guideViewportSize = newSize
                draft.updateViewportSize(newSize)
            }
        }
        .presentationDragIndicator(.visible)
        .presentationDetents([.large])
    }

    private var isActiveCropDefaultPlacement: Bool {
        let active = draft.activeCrop
        return active.zoom == 1.0 && active.horizontal == 0.5 && active.vertical == 0.5
    }

    private static func guideJSONValue(for crop: NormalizedBackgroundCrop) -> JSONValue {
        .dictionary([
            "aspect_ratio": .double(crop.aspectRatio),
            "zoom": .double(crop.zoom),
            "horizontal": .double(crop.horizontal),
            "vertical": .double(crop.vertical)
        ])
    }

    private var editorPageBackground: Color {
        Color(uiColor: .systemBackground)
    }

    private var cropCanvasBackground: Color {
        if colorScheme == .dark {
            return Color.black.opacity(0.9)
        }
        return Color(uiColor: .systemBackground)
    }

    private var cropMaskColor: Color {
        if colorScheme == .dark {
            return Color.black.opacity(0.5)
        }
        return Color.white.opacity(0.7)
    }

    private var cropBorderColor: Color {
        if colorScheme == .dark {
            return .white.opacity(0.95)
        }
        return Color(uiColor: .label).opacity(0.8)
    }

    private func editingGesture(cropRect: CGRect) -> some Gesture {
        let drag = DragGesture()
            .updating($dragTranslation) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                let zoomed = draft.activeCrop.applyingZoomMultiplier(Double(pinchScale))
                let unit = zoomed.unitRect(for: sourceImage.size)
                let renderedSize = CGSize(
                    width: cropRect.width / max(unit.width, 0.0001),
                    height: cropRect.height / max(unit.height, 0.0001)
                )
                let moved = zoomed.moved(
                    by: value.translation,
                    displayedImageSize: renderedSize,
                    sourceSize: sourceImage.size
                )
                draft.activeCrop = NormalizedBackgroundCrop(
                    aspectRatio: draft.activeCrop.aspectRatio,
                    zoom: draft.activeCrop.zoom,
                    horizontal: moved.horizontal,
                    vertical: moved.vertical
                )
            }

        let pinch = MagnificationGesture()
            .updating($pinchScale) { value, state, _ in
                state = value
            }
            .onEnded { value in
                draft.activeCrop = draft.activeCrop.applyingZoomMultiplier(Double(value))
            }

        return drag.simultaneously(with: pinch)
    }

    private func cropRect(in size: CGSize, aspectRatio: CGFloat) -> CGRect {
        // 给裁切框预留足够安全边距，避免边框贴边被裁掉。
        // 手表比例更接近正方形，优先加大水平边距，确保左右边框始终可见。
        let horizontalInset: CGFloat = aspectRatio > 0.7 ? 40 : 22
        let verticalInset: CGFloat = aspectRatio > 0.7 ? 24 : 20
        let maxWidth = max(size.width - horizontalInset * 2, 1)
        let maxHeight = max(size.height - verticalInset * 2, 1)

        let widthBasedHeight = maxWidth / aspectRatio
        let cropSize: CGSize
        if widthBasedHeight <= maxHeight {
            cropSize = CGSize(width: maxWidth, height: widthBasedHeight)
        } else {
            cropSize = CGSize(width: maxHeight * aspectRatio, height: maxHeight)
        }

        let origin = CGPoint(
            x: (size.width - cropSize.width) / 2,
            y: (size.height - cropSize.height) / 2
        )
        return CGRect(origin: origin, size: cropSize)
    }

    @ViewBuilder
    private func cropOverlay(canvasSize: CGSize, cropRect: CGRect) -> some View {
        ZStack {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: canvasSize))
                path.addRoundedRect(
                    in: cropRect,
                    cornerSize: CGSize(width: 20, height: 20),
                    style: .continuous
                )
            }
            .fill(cropMaskColor, style: FillStyle(eoFill: true))

            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(cropBorderColor, lineWidth: 2)
                .frame(width: cropRect.width, height: cropRect.height)
                .position(x: cropRect.midX, y: cropRect.midY)
        }
    }
}

private extension UIImage {
    nonisolated func normalizedForBackgroundEditing() -> UIImage {
        let pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
        guard pixelSize.width > 0, pixelSize.height > 0 else { return self }

        if imageOrientation == .up, scale == 1, cgImage != nil {
            return self
        }
        if imageOrientation == .up, let cgImage {
            return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
        }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: pixelSize))
        }
    }
}

private struct PickedBackgroundVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { receivedFile in
            let fileExtension = receivedFile.file.pathExtension.isEmpty ? "mov" : receivedFile.file.pathExtension
            let temporaryURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("background-\(UUID().uuidString).\(fileExtension)")
            if FileManager.default.fileExists(atPath: temporaryURL.path) {
                try FileManager.default.removeItem(at: temporaryURL)
            }
            try FileManager.default.copyItem(at: receivedFile.file, to: temporaryURL)
            return PickedBackgroundVideo(url: temporaryURL)
        }
    }
}

private struct FileImage: View {
    let filename: String
    let itemSize: CGSize
    let crop: NormalizedBackgroundCrop?
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private struct LoadKey: Equatable {
        let filename: String
        let target: DisplayImageTarget
    }

    var body: some View {
        let target = DisplayImageTarget(
            size: CGSize(width: max(itemSize.width, 1), height: max(itemSize.height, 1)),
            scale: max(displayScale, 1),
            fillsBounds: true,
            crop: crop
        )
        Group {
            if let image {
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                    if ConfigLoader.isVideoBackgroundFile(filename) {
                        Image(systemName: "play.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white)
                            .shadow(radius: 4)
                    }
                }
            } else {
                ZStack {
                    Rectangle().fill(Color.secondary.opacity(0.1))
                    ProgressView()
                }
            }
        }
        .task(id: LoadKey(filename: filename, target: target)) {
            await loadImage(target: target)
        }
    }

    private func loadImage(target: DisplayImageTarget) async {
        if ConfigLoader.isVideoBackgroundFile(filename) {
            let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(filename)
            let maxPixelSize = CGSize(width: CGFloat(target.width), height: CGFloat(target.height))
            let loaded = await Task.detached(priority: .utility) {
                Self.makeVideoThumbnail(from: url, maximumSize: maxPixelSize)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                image = loaded
            }
            return
        }

        let prepared = await DisplayImageLoader.shared.background(named: filename, target: target)
        guard !Task.isCancelled else { return }
        await MainActor.run {
            image = prepared?.image
        }
    }

    nonisolated private static func makeVideoThumbnail(from url: URL, maximumSize: CGSize) -> UIImage? {
        let asset = AVAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize
        guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
