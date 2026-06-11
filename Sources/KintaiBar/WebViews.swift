import AppKit
import WebKit

let kintaiURL = URL(string: "https://kintaiplus.freee.co.jp/independent/recorder2/personal/")!

/// WKWebView の navigator.geolocation を、設定座標を返すように上書きするポリフィル。
/// window.__kintaiCoords を見て応答し、未設定なら本来の挙動にフォールバックする。
func geolocationPolyfillJS(lat: Double, lng: Double) -> String {
    """
    (function(){
        window.__kintaiCoords = { latitude: \(lat), longitude: \(lng), accuracy: 35 };
        if (!navigator.geolocation) return;
        var origGet = navigator.geolocation.getCurrentPosition.bind(navigator.geolocation);
        var origWatch = navigator.geolocation.watchPosition.bind(navigator.geolocation);
        function fake(){
            var c = window.__kintaiCoords;
            if (!c) return null;
            return { coords: { latitude: c.latitude, longitude: c.longitude, accuracy: c.accuracy || 35,
                     altitude: null, altitudeAccuracy: null, heading: null, speed: null }, timestamp: Date.now() };
        }
        navigator.geolocation.getCurrentPosition = function(success, error, opts){
            var p = fake();
            if (p) { try { success(p); } catch(e){} }
            else { try { origGet(success, error, opts); } catch(e){ if(error) error({code:1, message:'denied'}); } }
        };
        navigator.geolocation.watchPosition = function(success, error, opts){
            var p = fake();
            if (p) { try { success(p); } catch(e){} return 9999; }
            try { return origWatch(success, error, opts); } catch(e){ if(error) error({code:1, message:'denied'}); return 9999; }
        };
        if (navigator.permissions && navigator.permissions.query) {
            var origQ = navigator.permissions.query.bind(navigator.permissions);
            navigator.permissions.query = function(d){
                if (d && d.name === 'geolocation' && window.__kintaiCoords) return Promise.resolve({ state:'granted', onchange:null });
                return origQ(d);
            };
        }
    })();
    """
}

/// WKScriptMessageHandler の循環参照を避けるためのラッパー
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(c, didReceive: message)
    }
}

/// ポップオーバーに表示する打刻ページ。打刻ボタンのクリックを監視し、
/// 画面上部に今日の打刻状況バナーを注入して表示する。
final class WebViewController: NSViewController, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    private(set) var webView: WKWebView!
    var onPunchButtonClicked: ((String) -> Void)?
    private var latestPunches: TodayPunches?

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()

        // 打刻ボタンのクリックをネイティブ側へ通知する
        let js = """
        document.addEventListener('click', function(e) {
            var btn = e.target.closest('.record-btn-outer');
            if (btn) {
                var msg = btn.querySelector('.record-btn-message');
                if (msg && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.punch) {
                    window.webkit.messageHandlers.punch.postMessage(msg.textContent.trim());
                }
            }
        }, true);
        """
        let script = WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        config.userContentController.add(WeakScriptMessageHandler(self), name: "punch")

        // WKWebView は navigator.geolocation を素では使えないので、設定の座標を返すよう上書きする。
        // ページ側スクリプトより先に効かせるため atDocumentStart で注入する。
        let s = Settings.shared
        let geoScript = WKUserScript(source: geolocationPolyfillJS(lat: s.latitude, lng: s.longitude),
                                     injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(geoScript)

        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 640), configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: kintaiURL))
        view = webView
    }

    func reload() {
        webView.load(URLRequest(url: kintaiURL))
    }

    func load(_ url: URL) {
        webView.load(URLRequest(url: url))
    }

    /// 表示中の打刻ページで「タイムカード」リンクをクリックして勤務表を開く
    func openTimecard() {
        let js = """
        (function() {
            var els = Array.from(document.querySelectorAll('a, button, span'));
            var tc = els.find(function(el) { return el.textContent.trim() === 'タイムカード'; });
            if (tc) { tc.click(); return true; }
            return false;
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 裏で取得した今日の打刻状況を受け取り、表示中のページに注入する
    func updatePunches(_ punches: TodayPunches) {
        latestPunches = punches
        injectBanner()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 設定が変わっていても反映されるよう、座標を最新値で更新しておく
        pushGeolocation()
        // 打刻ページのボタン等がJSで描画されるのを待ってからバナーを注入する
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.injectBanner()
        }
    }

    /// 表示中のページに現在の設定座標を反映する（getCurrentPosition が読む値を更新）
    private func pushGeolocation() {
        guard isViewLoaded, webView != nil else { return }
        let s = Settings.shared
        guard s.geoEnabled else { return }
        let js = "window.__kintaiCoords = { latitude: \(s.latitude), longitude: \(s.longitude), accuracy: 35 };"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 今日の打刻状況バナーを `.content` の先頭（無ければ body 先頭）に挿入・更新する
    private func injectBanner() {
        // まだポップオーバーを開いておらず view 未生成のときは保留（次の didFinish で注入される）
        guard isViewLoaded, webView != nil, let p = latestPunches else { return }
        let items: [[String: Any]] = PunchType.allCases.map { t in
            let v = p.times[t] ?? []
            return ["label": t.displayName, "value": v.joined(separator: ", "), "done": !v.isEmpty]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: items),
              let json = String(data: data, encoding: .utf8) else { return }

        // 2行目：現時点（退勤済なら退勤まで）の実労働時間と休憩合計
        var line2 = ""
        if let r = p.workedAndBreakMinutes() {
            let onBreak = WorkState.derive(from: p) == .onBreak
            let done = p.has(.clockOut)
            let head = done ? "本日の勤務" : (onBreak ? "勤務（休憩中）" : "現在の勤務")
            line2 = "\(head) \(TodayPunches.formatDuration(r.worked))"
            if r.brk > 0 { line2 += "　休憩 \(TodayPunches.formatDuration(r.brk))" }
        }
        let line2JSON = (try? JSONSerialization.data(withJSONObject: [line2]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"

        let js = """
        (function(){
            var items = \(json);
            var line2 = \(line2JSON)[0];
            var id = 'kintaibar-banner';
            var el = document.getElementById(id);
            if (!el) {
                el = document.createElement('div');
                el.id = id;
                var host = document.querySelector('.content') || document.body;
                host.insertBefore(el, host.firstChild);
            }
            el.style.cssText = 'margin:8px 12px;padding:10px 12px;border-radius:10px;background:#eef5fb;border:1px solid #cfe0ee;font-family:-apple-system,BlinkMacSystemFont,sans-serif;line-height:1.5;';
            var title = '<div style="font-size:11px;color:#6b7c8c;margin-bottom:6px;font-weight:600;">きょうの打刻</div>';
            var row = items.map(function(it){
                var color = it.done ? '#1b6fb3' : '#c0392b';
                var val = it.done ? it.value : '未';
                return '<span style="display:inline-block;margin-right:16px;font-size:14px;"><span style="color:#6b7c8c;">'+it.label+'</span> <b style="color:'+color+';">'+val+'</b></span>';
            }).join('');
            var second = line2 ? '<div style="margin-top:7px;padding-top:7px;border-top:1px solid #dce8f2;font-size:14px;color:#2c3e50;font-weight:600;">'+line2+'</div>' : '';
            el.innerHTML = title + '<div>' + row + '</div>' + second;

            // 押し間違い防止：今日すでに打刻済みのボタンを非活性化し「✓ 済」を表示する
            document.querySelectorAll('#buttons .record-btn-outer').forEach(function(btn){
                var msg = btn.querySelector('.record-btn-message');
                if (!msg) return;
                var label = msg.textContent.trim();
                var it = items.find(function(x){ return x.label === label; });
                var done = it && it.done;
                var badge = btn.querySelector('.kintai-done-badge');
                if (done) {
                    btn.style.pointerEvents = 'none';
                    btn.style.opacity = '0.4';
                    btn.style.filter = 'grayscale(1)';
                    btn.style.position = 'relative';
                    if (!badge) {
                        badge = document.createElement('div');
                        badge.className = 'kintai-done-badge';
                        badge.textContent = '✓ 済';
                        badge.style.cssText = 'position:absolute;top:4px;right:6px;font-size:11px;color:#fff;background:#27ae60;border-radius:8px;padding:1px 7px;font-weight:700;z-index:5;';
                        btn.appendChild(badge);
                    }
                } else {
                    btn.style.pointerEvents = '';
                    btn.style.opacity = '';
                    btn.style.filter = '';
                    if (badge) badge.remove();
                }
            });
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "punch", let label = message.body as? String else { return }
        onPunchButtonClicked?(label)
    }

    /// window.open / target=_blank を同じWebView内で開く（標準では黙って無視されるため）
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

/// スクレイプ結果のテーブル行 + ページ全文テキスト
/// source: "monthly"（クラウドの勤務表）または "recorder"（アプリ内打刻履歴モーダル）
struct HistoryPayload: Codable {
    let source: String
    let rows: [[String]]
    let text: String
}

enum ScrapeResult {
    case ok(HistoryPayload)
    case needsLogin
    case error(String)
}

/// 画面に出さない WKWebView で打刻ページ（安定URL）を開き、「タイムカード」リンクを
/// JSでクリックしてクラウドの勤務表へ遷移し、今日の打刻状況を取得する。
/// admin URL はセッション毎にパスごと変わるため、保存URLには頼らずこの動線で辿る。
/// 表示用 WebView と同じ default データストアを使うので、ログインセッションを共有できる。
final class HistoryScraper: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var webView: WKWebView!
    var onResult: ((ScrapeResult) -> Void)?
    private var inFlight = false
    private var generation = 0
    private var clickedTimecard = false

    override init() {
        super.init()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 1400), configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func refresh() {
        guard !inFlight else { return }
        inFlight = true
        clickedTimecard = false
        generation += 1
        let gen = generation
        // 安定した打刻ページから入る。ここで「タイムカード」リンクをクリックして勤務表へ飛ぶ。
        webView.load(URLRequest(url: kintaiURL))
        // 段数が増えたので少し長めに（クリック→遷移→描画まで）
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self, self.inFlight, self.generation == gen else { return }
            self.finish(.error("タイムアウト"))
        }
    }

    /// window.open / target=_blank を同じ WebView 内で開く（タイムカードが別タブで開く場合の保険）
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // タイムカードへ遷移した後の didFinish はポーリング側に任せ、ここでは無視する
        guard !clickedTimecard else { return }
        // 打刻ページのJS初期化を待ってから「タイムカード」リンクを探す
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.gotoTimecard()
        }
    }

    /// 打刻ページ上の「タイムカード」リンクをクリックして勤務表へ遷移する。
    /// 既に勤務表テーブルが見えていればそのまま回収する。
    private func gotoTimecard() {
        guard inFlight else { return }
        let js = """
        (function() {
            if (document.querySelector('input[type=password]')) return 'login';
            if (document.querySelector('td[data-ht-sort-index]')) return 'hastable';
            var links = Array.from(document.querySelectorAll('a, button, span'));
            var tc = links.find(function(el) { return el.textContent.trim() === 'タイムカード'; });
            if (tc) { tc.click(); return 'clicked'; }
            // 打刻ページの要素すら無ければ未ログイン扱い
            if (!document.getElementById('employee_name') && !document.getElementById('buttons')) return 'login';
            return 'notc';
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, error in
            guard let self else { return }
            if error != nil {
                self.finish(.error("JS実行エラー"))
                return
            }
            switch result as? String {
            case "hastable":
                self.collectMonthly()
            case "clicked":
                self.clickedTimecard = true
                self.waitForMonthlyTable(attemptsLeft: 12)
            case "login":
                self.finish(.needsLogin)
            default:
                self.finish(.error("「タイムカード」リンクが見つかりません"))
            }
        }
    }

    /// 「タイムカード」クリック後、テーブルが描画されるまで一定間隔で確認する
    private func waitForMonthlyTable(attemptsLeft: Int) {
        guard inFlight else { return }
        let js = """
        (function() {
            if (document.querySelector('input[type=password]')) return 'login';
            if (document.querySelector('td[data-ht-sort-index]')) return 'hastable';
            return 'wait';
        })();
        """
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.inFlight else { return }
            self.webView.evaluateJavaScript(js) { result, _ in
                switch result as? String {
                case "hastable":
                    self.collectMonthly()
                case "login":
                    self.finish(.needsLogin)
                default:
                    if attemptsLeft > 1 {
                        self.waitForMonthlyTable(attemptsLeft: attemptsLeft - 1)
                    } else {
                        self.finish(.error("勤務表のテーブルが描画されませんでした"))
                    }
                }
            }
        }
    }

    /// 勤務表の各行から data-ht-sort-index で日付・出退勤・休憩の打刻セルを抜き出す
    private func collectMonthly() {
        let js = """
        (function() {
            var rows = [];
            document.querySelectorAll('tr').forEach(function(tr) {
                function cellText(key) {
                    var td = tr.querySelector('td[data-ht-sort-index="' + key + '"]');
                    return td ? td.textContent.replace(/\\s+/g, ' ').trim() : '';
                }
                var date = cellText('FULL_DATE');
                if (!date) return;
                rows.push([
                    date,
                    cellText('START_TIMERECORD'),
                    cellText('END_TIMERECORD'),
                    cellText('REST_START_TIMERECORD'),
                    cellText('REST_END_TIMERECORD')
                ]);
            });
            var text = document.body.innerText;
            return JSON.stringify({ source: 'monthly', rows: rows, text: text });
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self else { return }
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let payload = try? JSONDecoder().decode(HistoryPayload.self, from: data) else {
                self.finish(.error("勤務表の取得失敗"))
                return
            }
            self.finish(.ok(payload))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.error(error.localizedDescription))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.error(error.localizedDescription))
    }

    private func finish(_ result: ScrapeResult) {
        guard inFlight else { return }
        inFlight = false
        onResult?(result)
    }
}
