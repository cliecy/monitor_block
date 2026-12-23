import Foundation

extension AudioManager {
    /// 当前可写入场景的亮度与声音输出。只收录真正从显示器读到过的亮度，读不到就不保存。
    public func sceneDevices(for displays: [DisplayInfo]) -> (brightness: [String: Int], audioOutput: SceneAudioOutput?) {
        updateKnownDisplays(displays)
        let endpoints = listDDCEndpoints()
        let brightness = matchAllDDCEndpoints(for: displays, endpoints: endpoints).compactMapValues { index -> Int? in
            guard let endpoint = endpoints.first(where: { $0.index == index }),
                  let capabilities = endpoint.capabilities,
                  capabilities.isReachable, capabilities.supportsBrightness else { return nil }
            return endpoint.currentBrightness
        }
        let output = listOutputDevices().first(where: \.isDefault).map { SceneAudioOutput(uid: $0.uid, name: $0.name) }
        return (brightness, output)
    }

    /// 恢复场景的亮度与声音输出，返回未能恢复的说明。
    /// 刚点亮的显示器要过几秒才响应 DDC、才出现声音设备，因此会重试；每次都按 UUID 重新匹配通道，不会写到另一台屏上。
    public func restoreSceneDevices(
        _ scene: LayoutPreset,
        displays: @escaping @MainActor () -> [DisplayInfo],
        attempts: Int = 4,
        pause: () async -> Void = { try? await Task.sleep(nanoseconds: 1_500_000_000) }
    ) async -> [String] {
        var brightness = (scene.displays ?? []).filter { $0.isOn && $0.brightness != nil }
        var audioOutput = scene.audioOutput

        for attempt in 0..<attempts {
            if attempt > 0 { await pause() }
            let live = await displays()
            if Task.isCancelled { return [] }
            updateKnownDisplays(live)

            // 没接的显示器已在场景结果中说明，这里不再重复
            brightness.removeAll { state in
                !live.contains { $0.uuid == state.uuid && $0.isEnabledForDisplay }
            }
            let endpoints = matchAllDDCEndpoints(for: live)
            brightness.removeAll { state in
                guard !Task.isCancelled, let index = endpoints[state.uuid], let value = state.brightness else { return false }
                return setDDCBrightness(value, endpointIndex: index, displayUUID: state.uuid)
            }

            if let wanted = audioOutput, !Task.isCancelled,
               let device = listOutputDevices().first(where: { $0.uid == wanted.uid }),
               device.isDefault || selectOutputDevice(id: device.id) {
                audioOutput = nil
            }
            if Task.isCancelled { return [] }
            if brightness.isEmpty && audioOutput == nil { return [] }
        }

        var issues = brightness.map { "「\($0.name)」亮度未恢复" }
        if let audioOutput {
            issues.append("声音输出「\(audioOutput.name)」不可用")
        }
        return issues
    }
}
