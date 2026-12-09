import CoreGraphics
import ETOSCore
import Testing
@testable import ETOS_LLM_Studio_App

struct BackgroundCropGeometryTests {
    @Test("手机背景比例随折叠和分屏的可用空间变化")
    func phoneRatioUsesCurrentViewport() {
        let outer = CGSize(width: 390, height: 700)
        let inner = CGSize(width: 744, height: 570)
        let split = CGSize(width: 340, height: 570)

        #expect(BackgroundCropTarget.phone.aspectRatio(in: outer) == outer.width / outer.height)
        #expect(BackgroundCropTarget.phone.aspectRatio(in: inner) == inner.width / inner.height)
        #expect(BackgroundCropTarget.phone.aspectRatio(in: split) == split.width / split.height)
        #expect(BackgroundCropTarget.phone.aspectRatio(in: outer) < 1)
        #expect(BackgroundCropTarget.phone.aspectRatio(in: inner) > 1)
    }

    @Test("为手表裁切时不随手机折叠改变目标比例")
    func watchRatioIsIndependentOfHostViewport() {
        #expect(BackgroundCropTarget.watch.aspectRatio(in: CGSize(width: 390, height: 700)) == 0.82)
        #expect(BackgroundCropTarget.watch.aspectRatio(in: CGSize(width: 744, height: 570)) == 0.82)
    }

    @Test("切换手机与手表比例时各自保留独立缩放和位置，不再互相覆盖丢失")
    func switchingTargetsPreservesIndependentPhoneAndWatchFraming() {
        let viewport = CGSize(width: 390, height: 780)
        var draft = BackgroundCropDraftState(initialTarget: .watch, viewportSize: viewport)

        // 先在手表比例调整缩放和偏移
        draft.activeCrop = NormalizedBackgroundCrop(
            aspectRatio: Double(BackgroundCropTarget.watch.aspectRatio(in: viewport)),
            zoom: 2.6,
            horizontal: 0.9,
            vertical: 0.15
        )
        let tunedWatch = draft.watch

        // 切换到手机比例调整另一套位置
        draft.selectedTarget = .phone
        draft.activeCrop = NormalizedBackgroundCrop(
            aspectRatio: Double(BackgroundCropTarget.phone.aspectRatio(in: viewport)),
            zoom: 1.8,
            horizontal: 0.2,
            vertical: 0.75
        )
        let tunedPhone = draft.phone

        // 切回手表比例并导出保存记录：双端参数均完好无损
        draft.selectedTarget = .watch
        #expect(draft.watch == tunedWatch)
        #expect(draft.phone == tunedPhone)

        let record = draft.makeRecord(updatedAt: 42)
        #expect(record.watch == tunedWatch)
        #expect(record.phone == tunedPhone)

        // 重置当前选中的手表比例不影响手机比例，折叠屏展开仅更新手机比例宽高比
        draft.resetSelectedTarget()
        #expect(draft.watch == NormalizedBackgroundCrop(aspectRatio: 0.82))
        #expect(draft.phone == tunedPhone)

        let unfolded = CGSize(width: 744, height: 570)
        draft.updateViewportSize(unfolded)
        #expect(draft.phone.zoom == tunedPhone.zoom)
        #expect(draft.phone.horizontal == tunedPhone.horizontal)
        #expect(draft.phone.vertical == tunedPhone.vertical)
        #expect(abs(draft.phone.aspectRatio - Double(unfolded.width / unfolded.height)) < 0.00001)

        // 重新打开已有记录时完整重放双端参数
        let reopened = BackgroundCropDraftState(initialTarget: .phone, viewportSize: viewport, existingRecord: record)
        #expect(reopened.phone == tunedPhone)
        #expect(reopened.watch == tunedWatch)
    }
}
