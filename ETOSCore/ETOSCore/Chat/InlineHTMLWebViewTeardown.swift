public enum InlineHTMLMediaCleanup {
    public static let script = """
    (() => {
      function stop(frame) {
        try {
          frame.speechSynthesis?.cancel();
          for (const media of frame.document.querySelectorAll('audio, video')) {
            media.pause();
            const sources = media.querySelectorAll('source[src]');
            if (!media.srcObject && !media.hasAttribute('src') && !sources.length) continue;
            media.srcObject = null;
            media.removeAttribute('src');
            for (const source of sources) source.removeAttribute('src');
            media.load();
          }
          for (let i = 0; i < frame.frames.length; i++) stop(frame.frames[i]);
        } catch {}
      }
      stop(window);
    })();
    """
}

#if os(iOS) || os(macOS)
import WebKit

extension WKWebView {
    @MainActor func stopInlineHTMLMedia() {
        pauseAllMediaPlayback(completionHandler: nil)
        closeAllMediaPresentations {}
        evaluateJavaScript(InlineHTMLMediaCleanup.script, completionHandler: nil)
        stopLoading()
    }

    /// 仅由网页所有者在销毁时调用。空文档同时释放子框架、游离音频和定时器。
    @MainActor public func unloadInlineHTML() {
        navigationDelegate = nil
        uiDelegate = nil
        configuration.userContentController.removeAllScriptMessageHandlers()
        configuration.userContentController.removeAllUserScripts()
        setAllMediaPlaybackSuspended(true, completionHandler: nil)
        stopInlineHTMLMedia()
        loadHTMLString("", baseURL: nil)
    }
}
#endif
