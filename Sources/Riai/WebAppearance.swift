import Foundation

enum WebAppearance {
    // Use one tinted SVG background for every row. A separate mask per icon
    // was adding work to WebKit hit testing even over the conversation.
    static func update(for service: AIService) -> String {
        #"""
        if (\#(pageCheck(service))) {
            const style = document.getElementById('riai-glass-style');
            const media = enabled ? 'all' : 'not all';
            if (style && style.media !== media) style.media = media;
            const root = document.documentElement;
            root?.toggleAttribute('data-riai-reduce-transparency', reduceTransparency);
            if (root && root.style.getPropertyValue('--riai-system-accent') !== color) {
                const icon = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
                    <path d="M5 12h-2a1.5 1.5 0 0 1-1.5-1.5v-7A1.5 1.5 0 0 1 3 2h10a1.5 1.5 0 0 1 1.5 1.5v7A1.5 1.5 0 0 1 13 12H8l-3 2.5z"
                        fill="none" stroke="${color}" stroke-width="1.25" stroke-linejoin="round"/>
                </svg>`;
                root.style.setProperty('--riai-system-accent', color);
                root.style.setProperty('--riai-chat-icon', `url("data:image/svg+xml,${encodeURIComponent(icon)}")`);
            }
        }
        """#
    }

    private static func pageCheck(_ service: AIService) -> String {
        let routes = AIService.accountPaths.joined(separator: "|").replacingOccurrences(of: "/", with: #"\/"#)
        return #"location.origin === 'https://\#(service.host)' && !/^\/(?:\#(routes))(?:\/|$)/i.test(location.pathname)"#
    }

    static func install(for service: AIService, enabled: Bool, accent: String, reduceTransparency: Bool = false) -> String {
        let sidebar = sidebarStyle(for: service)
        let stylesheet = palette + sidebar + popups(for: service) + menuItems + (service == .grok ? "" : controlMaterials(for: service))
        return #"""
        (() => {
            if (!(\#(pageCheck(service)))) return;
            if (document.getElementById('riai-glass-style')) return;
            globalThis.riaiStyleEvents?.abort();
            const events = globalThis.riaiStyleEvents = new AbortController();
            // The isolated world belongs to this document and this pane.
            let recentControl, foldStyle, motionTarget, motionTimer;
            const panelSelector = ':is(\#(sidebarSelector(for: service)))';
            const stopMotion = () => {
                motionTarget?.removeAttribute('data-riai-toggling');
                motionTarget = null;
                clearTimeout(motionTimer);
            };
            events.signal.addEventListener('abort', stopMotion, {once:true});
            \#(service == .grok ? "" : controlLookup(for: service))
            globalThis.riaiToggleSidebar = () => {
                if (!(\#(pageCheck(service)))) return false;
                // Two outstanding toggles on the same page cancel each other.
                if (globalThis.riaiCancelPendingSidebar?.()) return true;
                \#(toggle(for: service))
            };
            const nodes = [];
            const installStyle = () => {
                if (!document.documentElement || !(\#(pageCheck(service)))) return;
                const host = document.head || document.documentElement;
                if (nodes.length) {
                    for (const node of nodes) {
                        if (!node.isConnected && !document.getElementById(node.id)) host.append(node);
                    }
                    return;
                }
                const enabled = \#(enabled);
                const reduceTransparency = \#(reduceTransparency);
                const color = '\#(accent)';
                if (\#(service == .grok)) {
                    const chrome = document.createElement('style');
                    chrome.id = 'riai-page-style';
                    chrome.textContent = `\#(service == .grok ? pageChrome : "")`;
                    nodes.push(chrome);
                }
                const controls = document.createElement('style');
                controls.id = 'riai-sidebar-controls';
                controls.textContent = `\#(controlStyle(for: service))`;
                nodes.push(controls);
                const style = document.createElement('style');
                style.id = 'riai-glass-style';
                style.textContent = `\#(stylesheet)`;
                nodes.push(style);
                host.append(...nodes);
                \#(update(for: service))
            };
            installStyle();
            const signal = events.signal;
            \#(fileDrop(for: service))
            \#(service == .grok ? grokComposition : "")
            \#(service == .gemini ? geminiAppPromotion : "")
            \#(service == .chatGPT ? chatComposerStyle : "")
            document.addEventListener('DOMContentLoaded', installStyle, {once:true, signal});
            addEventListener('pageshow', installStyle, {signal});
            document.addEventListener('visibilitychange', () => {
                if (!document.hidden) installStyle();
            }, {signal});
        })();
        """#
    }

    // WebKit can end composition before the confirming keydown (IME code 229).
    // Keep the native default action and let the next ordinary Return through.
    private static let grokComposition = #"""
    addEventListener('keydown', event => {
        if (!event.isComposing && event.keyCode !== 229) return;
        if (event.key !== 'Enter' && event.code !== 'Enter' && event.code !== 'NumpadEnter') return;
        const target = event.target;
        if (!(target instanceof Element) || !(target.matches('textarea') || target.isContentEditable)) return;
        if (target.closest(outsideChat + ',[role="menu"]') || !target.closest(chat + ',' + composer)) return;
        event.stopImmediatePropagation();
    }, {capture:true, signal});
    """#

    // Use this document's own attachment input. No file bytes or paths cross
    // the Swift bridge, and switching the selected pane cannot redirect a drop.
    private static func fileDrop(for service: AIService) -> String {
        #"""
        const outsideChat = 'aside,nav,dialog,[role="dialog"],[role="alertdialog"],[aria-modal=true],' +
            '[role="navigation"],[data-slot="sidebar"],[data-testid="sidebar"],[inert]';
        const composer = 'form,footer,fieldset,[data-slot="composer"],[data-testid="composer"],input-area,input-area-v2';
        const chat = 'main,[role="main"],chat-window';
        const attachmentInput = target => {
            if (!(target instanceof Element) || target.closest(outsideChat + ',input,select,[role="menu"]')) return;
            const editors = [...document.querySelectorAll('textarea,[contenteditable="true"],[contenteditable="plaintext-only"]')]
                .filter(el => !el.closest(outsideChat + ',[aria-disabled=true],[aria-hidden=true]') &&
                    !el.matches(':disabled,[readonly]') && el.getClientRects().length &&
                    getComputedStyle(el).visibility === 'visible');
            const editor = editors.find(el => el.matches('#prompt-textarea,#mobile-composer-prompt,[data-testid="chat-input"]'))
                ?? (editors.length === 1 ? editors[0] : null);
            if (!editor) return;
            const box = editor.closest(composer);
            if (!target.closest(chat) && !box?.contains(target) && !editor.contains(target)) return;
            const form = editor.closest('form');
            const targetForm = target.closest('form');
            if (targetForm && targetForm !== form) return;

            // Grok keeps its hidden file picker beside the form. Gemini and
            // ChatGPT also have separate media, photo and camera pickers.
            for (const scope of new Set([box, form, editor.closest(chat)])) {
                if (!scope) continue;
                const inputs = [...scope.querySelectorAll('input[type="file"]')].filter(el =>
                    !el.closest(outsideChat) && !el.matches('[capture],[webkitdirectory],[directory]') &&
                    (!el.form || el.form === form));
                if (!inputs.length) continue;
                const general = inputs.filter(el => !el.accept || el.closest('images-files-uploader'));
                const choices = general.length ? general : inputs;
                if (choices.length !== 1 || choices[0].matches(':disabled,[aria-disabled=true]')) return;
                return choices[0];
            }
        };
        const acceptsFile = (input, file) => !input.accept || input.accept.toLowerCase().split(',').some(value => {
            const type = value.trim();
            if (type.startsWith('.')) return file.name.toLowerCase().endsWith(type);
            if (type === '*/*') return true;
            if (type.endsWith('/*')) return file.type.startsWith(type.slice(0,-1));
            return type && type === file.type;
        });
        // A stationary drag generates many updates. Reuse only the hover
        // decision, then resolve the form again on release before sharing files.
        let hoverTarget;
        const handleFiles = event => {
            if (event.defaultPrevented || event.cancelBubble || !(\#(pageCheck(service)))) return;
            const transfer = event.dataTransfer;
            if (event.type === 'dragover') {
                if (event.target !== hoverTarget && !attachmentInput(event.target)) return;
                hoverTarget = event.target;
                event.preventDefault();
                transfer.dropEffect = 'copy';
                return;
            }
            const input = attachmentInput(event.target);
            if (!input) return;
            event.preventDefault();
            const files = transfer.files;
            if (!files.length || (!input.multiple && files.length > 1) ||
                [...transfer.items].some(item => item.webkitGetAsEntry?.()?.isDirectory) ||
                ![...files].every(file => acceptsFile(input, file))) return;
            input.files = files;
            input.dispatchEvent(new Event('input', {bubbles:true, composed:true}));
            input.dispatchEvent(new Event('change', {bubbles:true}));
        };
        // Listen last in the bubble phase, even if the SPA mounted its own
        // window handler after document start. A consumed event stays native.
        const afterWebsite = event => {
            if (event.type === 'drop') hoverTarget = null;
            removeEventListener(event.type, handleFiles);
            if (event.isTrusted && event.dataTransfer?.types.includes('Files')) {
                addEventListener(event.type, handleFiles, {once:true, signal});
            }
        };
        addEventListener('dragover', afterWebsite, {capture:true, signal});
        addEventListener('drop', afterWebsite, {capture:true, signal});
        addEventListener('dragleave', () => { hoverTarget = null; }, {capture:true, signal});
        """#
    }

    static func remove(for service: AIService) -> String {
        #"""
        if (location.origin !== 'https://\#(service.host)' || (\#(pageCheck(service)))) return;
        globalThis.riaiStyleEvents?.abort();
        delete globalThis.riaiToggleSidebar;
        document.getElementById('riai-glass-style')?.remove();
        document.getElementById('riai-page-style')?.remove();
        document.getElementById('riai-sidebar-controls')?.remove();
        globalThis.riaiCancelPendingSidebar?.();
        globalThis.riaiCloseDrawer?.(true);
        globalThis.riaiRestoreRail?.(true);
        document.getElementById('riai-fold-style')?.remove();
        document.querySelector('[data-riai-fold]')?.removeAttribute('data-riai-fold');
        document.documentElement?.removeAttribute('data-riai-reduce-transparency');
        document.documentElement?.style.removeProperty('--riai-system-accent');
        document.documentElement?.style.removeProperty('--riai-chat-icon');
        """#
    }

    private static let pageChrome = #"""
    header [data-testid="conversation-title"] { visibility: hidden !important; }
    :root[data-desktop-ui] {
        accent-color: var(--riai-system-accent, AccentColor);
        --grok-accent: var(--riai-system-accent, AccentColor) !important;
        --grok-bg-accent-secondary: color-mix(in srgb, var(--grok-accent) 14%, transparent) !important;
        --grok-bg-accent-secondary-hover: color-mix(in srgb, var(--grok-accent) 18%, transparent) !important;
        --grok-bg-accent-secondary-active: color-mix(in srgb, var(--grok-accent) 24%, transparent) !important;
        --grok-border-accent-primary: var(--grok-accent) !important;
        --grok-border-focus-primary: var(--grok-accent) !important;
        --grok-text-accent-primary: color-mix(in srgb, var(--grok-accent) 72%, CanvasText) !important;
        --grok-bg-text-selection: color-mix(in srgb, var(--grok-accent) 25%, transparent) !important;
    }
    """#

    // Grok removes aria-controls when collapsed, but keeps the keyboard shortcut.
    private static let sidebarToggle = #"button:is([aria-controls="app-sidebar"], [aria-keyshortcuts~="Meta+B"])"#

    // Keep the website's native handlers and responsive variants in the DOM.
    // The native toolbar owns this control even if glass styling is turned off.
    private static func controlLabels(for service: AIService) -> [String] {
        var labels = [
            "Open sidebar", "Close sidebar", "Toggle sidebar", "Expand sidebar", "Collapse sidebar",
            "Show sidebar", "Hide sidebar", "Open side navigation", "Close side navigation",
            "展开边栏", "收起边栏", "隐藏边栏", "显示边栏", "折叠边栏", "收合側邊欄", "展开侧栏", "收起侧栏",
            "收合側邊列", "展開側邊列", "關閉邊欄", "開啟邊欄", "收合側欄", "切換側邊列", "展開側邊欄",
            "折叠侧边栏", "显示侧边栏", "隐藏侧边栏", "Open the sidebar", "Close the sidebar",
            "打开边栏", "关闭边栏", "切换边栏", "打开侧边栏", "关闭侧边栏", "切换侧边栏",
            "展开侧边栏", "收起侧边栏", "打开侧栏", "关闭侧栏", "切换侧栏",
            "開啟側邊欄", "關閉側邊欄", "切換側邊欄", "開啟側欄", "關閉側欄", "切換側欄",
            "開啟側邊列", "關閉側邊列", "切換側邊列", "サイドバーを開く", "サイドバーを閉じる",
            "サイドバーを切り替える", "Seitenleiste öffnen", "Seitenleiste schließen", "Seitenleiste umschalten",
            "Abrir barra lateral", "Cerrar barra lateral", "Alternar barra lateral",
            "Öppna sidofältet", "Stäng sidofältet", "Άνοιγμα πλαϊνής γραμμής", "Κλείσιμο πλαϊνής γραμμής"
        ]
        if service == .gemini {
            labels += ["Main menu", "主菜单", "主選單", "メインメニュー", "Hauptmenü", "Menú principal", "Huvudmeny", "Κύριο μενού"]
        }
        return labels
    }

    private static func namedControls(for service: AIService) -> String {
        let named = controlLabels(for: service).map { #"[aria-label="\#($0)" i], [title="\#($0)" i]"# }.joined(separator: ",")
        // A full-window, iconless dismissal target must continue receiving clicks.
        return #":is(button,[role="button"]):is(\#(named)):not([tabindex="-1"]:not(:has(svg,mat-icon)))"#
    }

    // Some Gemini variants expose only a translated text label in the top bar.
    private static let geminiAppPromotion = #"""
    const topBar = 'header,[role=banner],bard-header,top-bar-actions,.top-bar-actions,.top-bar,.app-header';
    const promotion = /^(?:(?:get|download) (?:the )?(?:gemini )?app|取得應用程式|下載應用程式|获取应用|下载应用|アプリを入手|App herunterladen|Obtener la aplicación|Hämta appen|Λήψη εφαρμογής)$/i;
    const excluded = 'message-content,model-response,user-query,[role=dialog]';
    const checkButton = el => {
        if (el.closest(excluded)) return;
        const matches = [el.getAttribute('aria-label'), el.textContent, el.querySelector(".mdc-button__label")?.textContent]
            .some(text => text && promotion.test(text.trim()));
        el.toggleAttribute('data-riai-app-promotion', matches);
    };
    const buttons = 'button,a,[role=button]';
    const scanButtons = node => {
        if (node.matches(buttons)) checkButton(node);
        node.querySelectorAll(buttons).forEach(checkButton);
    };
    // Streaming responses add many descendants. Inspect button text only
    // inside a header, including headers replaced during client navigation.
    const scan = node => {
        if (node.nodeType !== 1 || !node.isConnected || node.closest(excluded)) return;
        if (node.closest(topBar)) scanButtons(node);
        else node.querySelectorAll(topBar).forEach(scanButtons);
    };
    const observer = new MutationObserver(records => {
        const changed = new Set();
        const added = new Set();
        for (const {target, addedNodes} of records) {
            if (target.nodeType === 1) {
                if (target.closest(excluded)) continue;
                const button = target.closest(buttons);
                if (button && button.closest(topBar)) changed.add(button);
            }
            for (const node of addedNodes) {
                if (node.nodeType === 1 && node.isConnected) added.add(node);
            }
        }
        changed.forEach(checkButton);
        for (const node of added) {
            // A single DOM commit can report the header and each of its children.
            let parent = node.parentElement;
            while (parent && !added.has(parent) && !changed.has(parent)) parent = parent.parentElement;
            if (!parent) scan(node);
        }
    });
    observer.observe(document, {childList:true, subtree:true});
    if (document.documentElement) scan(document.documentElement);
    signal.addEventListener('abort', () => observer.disconnect(), {once:true});
    """#

    // Keep site controls embedded in replies outside both the CSS and click paths.
    private static let replyContent = #"article,.markdown,[data-message-author-role],[data-testid^="conversation-turn-"],model-response,message-content,user-query,main [role="application"]"#

    private static func controlStyle(for service: AIService) -> String {
        // Only ChatGPT needs glyph and adjacent-button lookups. An extra
        // attribute scan costs more than the direct selectors on other sites.
        let candidate = service == .chatGPT ? #":where(button,[role="button"],[aria-controls],[data-testid])"# : ""
        let wrapper = service == .grok
            ? #", [data-leading-chrome] > span:has(> \#(sidebarToggle):only-child:not([data-riai-measure]))"# : ""
        let promotion = service == .gemini ? #"""
        :root :is([data-riai-app-promotion], get-app-button, download-app-button,
            [data-test-id="get-app-button"], [data-test-id="get-the-app-button"],
            [data-test-id="download-app-button"], [data-test-id="get-mobile-app-button"],
            button[aria-label="取得應用程式"], button[aria-label="Get the app" i]) {
            display: none !important;
        }
        """# : ""
        return #"""
        \#(promotion)
        \#(service == .chatGPT ? chatTitleStyle : "")
        \#(service == .chatGPT ? compactDrawerStyle : "")
        :root \#(candidate):is(\#(controlSelector(for: service)), \#(namedControls(for: service))):not([role="presentation"],[data-riai-measure],:where(:is(\#(replyContent)) *))\#(wrapper) {
            display: none !important;
        }
        """#
    }

    private static let opaquePalette = """
    --riai-blur: none;
    --riai-control: light-dark(#fff, #3c3c40);
    --riai-sidebar-fill: light-dark(#f4f4f7, #242427);
    --riai-sidebar-shadow: inset 0 0 0 1px var(--riai-secondary);
    --riai-popup-fill: light-dark(#fafafa, #29292c);
    --riai-popup-shadow: 0 0 0 1px var(--riai-secondary), 0 6px 18px #0002;
    --riai-drawer-fill: light-dark(#ebecf1, #28282e);
    --riai-grok-fill: light-dark(#ebebef, #29292c);
    """

    private static let palette = #"""
    :root {
        --riai-accent: var(--riai-system-accent, #007aff);
        --riai-ink: light-dark(#202024, #f3f3f6);
        --riai-secondary: color-mix(in srgb, var(--riai-ink) 62%, transparent);
        --riai-hover: color-mix(in srgb, var(--riai-ink) 7%, transparent);
        --riai-control: light-dark(rgb(255 255 255 / 56%), rgb(255 255 255 / 10%));
        --riai-rim: inset 0 1px 1px light-dark(#fffe, #fff3),
            inset 0 0 0 0.5px light-dark(#fff9, #fff2), 0 0 0 0.5px #0001, 0 2px 5px #0000000a;
        --riai-blur: saturate(160%) blur(16px);
        --riai-sidebar-fill:
            linear-gradient(136deg, light-dark(#ffffffc9, #ffffff17), transparent 27%, transparent 77%, #ffffff0b),
            linear-gradient(168deg, color-mix(in srgb, var(--riai-accent) 12%, transparent),
                transparent 43%, transparent 66%, color-mix(in srgb, var(--riai-accent) 7%, transparent)),
            light-dark(rgb(230 232 239 / 80%), rgb(40 40 46 / 84%));
        --riai-sidebar-shadow: inset 0 1px 1px light-dark(#fff, #ffffff42),
            inset 0 0 0 1px light-dark(#ffffff9e, #ffffff17),
            0 0 0 .5px light-dark(#0002, #0006), 0 4px 16px light-dark(#11152116, #0004);
        --riai-popup-fill: linear-gradient(135deg, light-dark(#ffffff80, #ffffff0d), transparent 45%),
            light-dark(rgb(245 245 248 / 88%), rgb(39 39 44 / 90%));
        --riai-popup-shadow: inset 0 1px 1px light-dark(#fff, #fff3),
            inset 0 0 0 0.5px light-dark(#fffb, #ffffff1f),
            0 1px 4px #00000012, 0 12px 36px light-dark(#14142124, #0006);
    }
    @media (max-width: 760px) {
        :root { --riai-blur: saturate(130%) blur(9px); }
    }
    @media (prefers-reduced-transparency: reduce), (prefers-contrast: more) {
        :root { \#(opaquePalette) }
    }
    :root[data-riai-reduce-transparency] { \#(opaquePalette) }

    """#

    private static let glassPanel = """
        content: "";
        position: absolute;
        inset: 6px 2px 8px 8px;
        z-index: -1;
        pointer-events: none;
        border-radius: 23px;
        background: var(--riai-sidebar-fill);
        box-shadow: var(--riai-sidebar-shadow);
        """

    private static let grokSidebar = #"""
    /* The desktop panel sits next to the conversation. Keep the highlights
       static so scrolling and resizing don't sample a window-height backdrop. */
    :where(aside#app-sidebar) { position: relative; }
    @media (prefers-reduced-motion: no-preference) {
        :where(#app-sidebar[data-riai-toggling], :root[data-riai-toggling] #app-sidebar) {
            transition: transform 210ms ease-out, translate 210ms ease-out, width 210ms ease-out;
        }
    }
    aside#app-sidebar {
        isolation: isolate;
        background: transparent !important;
        border-inline-end-color: transparent !important;
    }
    aside#app-sidebar::before {
        \#(glassPanel)
        background: var(--riai-grok-fill, var(--riai-sidebar-fill));
    }
    #app-sidebar > div:first-child:has(> header) {
        box-sizing: border-box;
        padding-inline: 8px 2px;
        padding-bottom: 8px;
    }
    #app-sidebar header { padding-inline-end: 8px !important; }

    [data-app-shell] [data-leading-chrome]:has(button[aria-keyshortcuts~="Meta+K"]),
    #app-sidebar header button[data-icon-button],
    #app-sidebar button[aria-keyshortcuts="Meta+J"],
    #app-sidebar footer > div:has([data-account-trigger]) {
        background: var(--riai-control) !important;
        border-color: transparent !important;
        border-radius: 999px !important;
        box-shadow: var(--riai-rim) !important;
    }
    [data-app-shell] [data-leading-chrome]:has(button[aria-keyshortcuts~="Meta+K"]) {
        margin-inline-start: 4px;
    }
    [data-app-shell] [data-leading-chrome] button[aria-keyshortcuts~="Meta+K"],
    #app-sidebar header button[data-icon-button] {
        color: var(--riai-ink) !important;
        border-radius: 50% !important;
    }
    #app-sidebar button[aria-keyshortcuts="Meta+J"] {
        background: linear-gradient(180deg, light-dark(#ffffff70, #ffffff10), transparent),
            var(--riai-control) !important;
    }
    #app-sidebar button[aria-keyshortcuts="Meta+J"] [data-sidebar-item-label] {
        font-weight: 600 !important;
    }
    #app-sidebar [data-sidebar-item-label],
    #app-sidebar [data-account-trigger] > span > span:last-child,
    #app-sidebar button:has(use[href$="-rocket"]) {
        font-family: -apple-system, system-ui, sans-serif !important;
        font-size: 13px !important;
        line-height: 20px !important;
        color: var(--riai-ink) !important;
    }
    #app-sidebar [data-reorder-item] button[aria-controls][aria-keyshortcuts] > span:first-child {
        font: 600 12px/18px -apple-system, system-ui, sans-serif !important;
        color: var(--riai-secondary) !important;
    }
    #app-sidebar button:has([data-sidebar-item-label]) [data-icon-size-owner] svg {
        color: var(--riai-accent);
    }
    #app-sidebar button[draggable]:not(:has(svg))::before {
        content: '';
        flex: 0 0 18px;
        height: 16px;
        background: var(--riai-chat-icon) center / contain no-repeat;
    }

    /* Keep Grok's row elements, including their trailing menu targets. */
    #app-sidebar [data-scroll-fade-viewport] button:has([data-sidebar-item-label]),
    #app-sidebar [data-scroll-fade-viewport] div:has(> button:is([draggable], [data-project-row])),
    #app-sidebar :is([data-account-trigger], [data-icon-button]) {
        border-radius: 999px !important;
    }
    #app-sidebar [data-scroll-fade-viewport] button:has([data-sidebar-item-label]) {
        height: 35px;
    }
    #app-sidebar [data-scroll-fade-viewport] button:has([data-sidebar-item-label]):hover,
    #app-sidebar [data-icon-button]:hover,
    #app-sidebar [data-account-trigger]:hover,
    [data-app-shell] [data-leading-chrome] button[aria-keyshortcuts~="Meta+K"]:hover {
        background-color: var(--riai-hover) !important;
    }
    #app-sidebar button[aria-keyshortcuts="Meta+J"]:hover,
    #app-sidebar header button[data-icon-button]:hover {
        background-color: light-dark(#ffffffdf, #ffffff38) !important;
    }
    #app-sidebar button:is([draggable], [data-project-row]):is([aria-current="page"], [aria-current="true"], [data-selected="true"]):not(div:has(> [aria-haspopup="menu"][aria-expanded="true"]) > button),
    #app-sidebar [data-scroll-fade-viewport] div:has(> button:is([draggable], [data-project-row])):has([aria-haspopup="menu"][aria-expanded="true"]) {
        background-color: color-mix(in srgb, var(--riai-accent) 18%, transparent) !important;
        box-shadow: inset 0 1px 1px light-dark(#ffffff8c, #ffffff26);
    }
    #app-sidebar [data-account-action] {
        background-color: transparent;
        border-color: transparent !important;
        box-shadow: none !important;
    }
    #app-sidebar button:has(use[href$="-rocket"]) {
        border-color: color-mix(in srgb, var(--riai-ink) 12%, transparent) !important;
    }
    #app-sidebar [data-scroll-fade-viewport]::-webkit-scrollbar { width: 6px; }
    #app-sidebar [data-scroll-fade-viewport]::-webkit-scrollbar-thumb,
    #app-sidebar [data-id][data-orientation="vertical"] > [data-orientation] {
        background: color-mix(in srgb, var(--riai-ink) 32%, transparent) !important;
        background-clip: padding-box !important;
        border: 1px solid transparent;
        border-radius: 8px;
    }
    #app-sidebar [data-scroll-fade-viewport]::-webkit-scrollbar-track { background: transparent; }

    """#

    // Style only the site's own navigation surface. In compact panels the site
    // may replace its sidebar with a drawer. Its positioning remains untouched.
    private static func sidebarSelector(for service: AIService) -> String {
        switch service {
        case .grok: "aside#app-sidebar"
        case .chatGPT:
            #"#ds-sidebar, #stage-slideover-sidebar, #stage-sidebar-tiny-bar, nav[data-slot="sidebar-rail"], [data-slot="sidebar"], [data-testid="sidebar"], [data-testid="history-sidebar"], aside:has(nav a[href^="/c/"]), [role="dialog"]:has(nav [data-octane-navigation-item="new_chat"]), [role="dialog"]:has(nav a[href^="/c/"])"#
        case .gemini:
            "bard-sidenav, mat-sidenav, mat-drawer, side-navigation, [data-test-id=side-navigation], [data-test-id=side-nav]"
        case .claude:
            #"[data-testid="menu-sidebar"], [data-testid="sidebar"], [data-testid="sidebar-nav"], [data-testid="sidebar-container"], :is(aside, nav, [role="navigation"]):has(a:is([href="/new"], [href^="/chat/"], [href^="/project/"]))"#
        case .lumo:
            // Lumo is opt-in and currently keeps Proton's own navigation. The
            // impossible marker makes the shared lookup a safe no-op until the
            // site exposes a stable sidebar contract.
            "[data-riai-lumo-sidebar]"
        }
    }

    private static func sidebarStyle(for service: AIService) -> String {
        if service == .grok { return grokSidebar }
        if service == .lumo { return "" }
        let selector = sidebarSelector(for: service)
        // Skip ordinary response nodes before matching structural :has() fallbacks.
        let candidate = switch service {
        case .chatGPT: ":where([id],aside,[role],[data-testid],[data-slot])"
        case .claude: ":where(aside,nav,[role],[data-testid])"
        default: ""
        }
        let rail = "\(candidate):is(\(selector))"
        let shell = "\(rail):not(\(rail) \(rail))"
        // Match the outer rail once per viewport. ChatGPT needs its accent
        // scoped to the rail and a separate desktop backing behind the rows.
        let border = """
        border-color: transparent !important;
        scrollbar-width: thin;
        """
        let fill = """
        background: var(--riai-sidebar-fill) !important;
        box-shadow: var(--riai-sidebar-shadow) !important;
        """
        let accent = "accent-color: var(--riai-accent);"
        let material = service == .chatGPT ? #"""
        @media (min-width: 768px) {
            :where(\#(shell)) { position: relative; }
            :root \#(shell) {
                \#(border)
                \#(accent)
                border-radius: 22px !important;
                isolation: isolate;
                background: transparent !important;
                box-shadow: none !important;
            }
            :root \#(shell)::before {
                \#(glassPanel)
            }
        }
        @media not all and (min-width: 768px) {
            :root \#(shell) {
                \#(border)
                \#(accent)
                \#(fill)
                border-radius: 22px !important;
            }
        }
        """# : #"""
        :root { \#(accent) }
        /* Claude scrolls the shell itself. Keep the glass on the viewport. */
        :root \#(shell) {
            \#(border)
            \#(fill)
            border-radius: 22px !important;
            \#(service == .claude ? "@media (min-width: 768px) { border-radius: 23px !important; }" : "")
        }
        """#
        let desktop = service == .gemini ? "" : #"""
        /* Only clear structural backing layers. A history row may use the same color token. */
        :root \#(shell) :is([data-sidebar="sidebar"], [data-slot="sidebar-inner"],
            [data-testid="sidebar-content"], [data-testid="sidebar-nav"]),
        :root \#(shell) :is(div.h-full, div.flex-1, header, footer, div:has(> nav)):is(
                .bg-token-sidebar-surface-primary, .bg-token-bg-elevated-secondary, .bg-token-bg-primary,
                .bg-bg-100, .bg-bg-200, .bg-bg-000, .bg-surface-sidebar) {
            background: transparent !important;
        }
        """#
        return #"""
        \#(material)
        :root.dark, :root[data-theme="dark"], body.dark-theme { color-scheme: dark; }
        :root.light, :root[data-theme="light"], body.light-theme { color-scheme: light; }
        \#(rail) :is(nav, .mat-drawer-inner-container, [role="navigation"], side-navigation-content) {
            background-color: transparent !important;
            scrollbar-width: thin;
        }
        \#(desktop)
        /* The desktop panel sits next to the page. Only a floating drawer
           needs backdrop sampling. Keep text behind it out of the foreground. */
        @media (max-width: 767px) {
            :root \#(shell) {
                background-color: light-dark(#ebecf1, #28282e) !important;
                box-shadow: var(--riai-popup-shadow) !important;
            }
            :root \#(shell):is([data-riai-drawer], [role="dialog"], .mat-drawer-over, [aria-modal="true"]) {
                background-color: var(--riai-drawer-fill, light-dark(#ebecf1e0, #28282ee8)) !important;
                -webkit-backdrop-filter: var(--riai-blur) !important;
                backdrop-filter: var(--riai-blur) !important;
            }
        }
        @media (prefers-reduced-motion: no-preference) {
            /* Zero specificity preserves site transitions and drag overrides. */
            :where([data-riai-toggling]):where(\#(selector)),
            :where(:root[data-riai-toggling]) :where(\#(selector)) {
                transition: transform 210ms ease-out, translate 210ms ease-out,
                    width 210ms ease-out, margin-inline-start 210ms ease-out;
            }
        }
        """#
    }

    // The account picker can open on the chat URL without a navigation.
    // Match auth controls and composite avatar rows without reading account text.
    // Track the sibling count on the button itself. This refreshes the dialog
    // when its close button disappears without the broad invalidation of
    // "button + *" when a reply action changes attributes. :where adds no weight.
    private static let chatAccountDialog = #"""
    :is(dialog,[role="dialog"],[aria-modal="true"]):is(
        :where(:has(button[data-w-component="button"]:nth-last-child(n+2))):has(
            button[data-w-component="button"]:first-child:nth-last-child(n+2) img
        ),
        :has(
            [data-testid*="login" i], [data-testid*="sign-up" i], [data-testid*="signup" i],
            [data-testid*="account-picker" i], [data-testid*="account-chooser" i],
            a[href^="/auth/"], form[action*="/auth/"], input[autocomplete="username"],
            button[data-w-component="button"] [data-testid*="avatar"]
        )
    )
    """#

    // Paint chrome and action buttons only. Conversation links, inline
    // controls, search results and menu rows own their own selection states.
    private static func controlMaterials(for service: AIService) -> String {
        let actions: String
        var underlay = ""
        var exclusions = ""
        switch service {
        case .grok: return ""
        case .lumo: return ""
        case .chatGPT:
            let guestSidebar = #"""
            :is(#ds-sidebar,#stage-slideover-sidebar,[data-slot="sidebar"],[data-testid="sidebar"]):has(
                [data-mobile-auth-entry-point="sidebar_bottom_unit"],[data-testid="login-button"])
            """#
            exclusions = #":not(\#(chatAccountDialog) *, :is(\#(guestSidebar)) *)"#
            // Desktop shortcuts can be siblings of the history, not its children.
            // The top and bottom scrims in both layouts cover the sidebar tint.
            underlay = #"""
            /* Refresh existing shortcuts on sign-in, as for slider menus. */
            \#(guestSidebar) { --riai-guest-sidebar: 1; }
            /* History mounts inside new wrappers after sign-in. Leave row
               backgrounds and sticky action controls owned by the site. */
            :root :is(#ds-sidebar,#stage-slideover-sidebar,[data-testid="history-sidebar"],[data-slot="sidebar"])
                :is(div,section):has(> nav, > div > nav),
            :root :is(#ds-sidebar,#stage-slideover-sidebar,[data-testid="history-sidebar"],[data-slot="sidebar"])
                :is(nav,[role="navigation"],div.overflow-y-auto,div.overflow-auto,[data-radix-scroll-area-viewport]):has(a[href^="/c/"], a[href^="/g/"]) {
                background: transparent !important;
            }
            :root div:has(> #ds-sidebar):has(> nav[data-slot="sidebar-rail"]),
            :root #ds-sidebar > div > span[aria-hidden="true"],
            :root #ds-sidebar > div > div > span[aria-hidden="true"],
            :root #ds-sidebar section:has([data-mobile-auth-entry-point="sidebar_bottom_unit"]),
            :root #stage-slideover-sidebar :is(.bg-token-sidebar-surface-primary, .bg-token-bg-elevated-secondary),
            :root :is(#stage-slideover-sidebar, #ds-sidebar) > :is(div,nav):only-child {
                background: transparent !important;
                border-color: transparent !important;
            }
            """#
            actions = #"""
            :is(nav[data-slot="sidebar-rail"], #ds-sidebar, #stage-slideover-sidebar, [data-testid="sidebar"],
                [data-testid="history-sidebar"], [data-slot="sidebar"], [role="dialog"] nav)
                :is([data-octane-navigation-item="new_chat"], [data-octane-navigation-item="search_chats"],
                     [data-mobile-auth-entry-point="sidebar_bottom_unit"], a[href="/"], a[href="/settings"],
                     button[aria-label="Search chats" i], button[aria-label="搜索聊天"]):not([data-header-wordmark]),
            :is([data-testid="create-new-chat-button"],[data-testid="sidebar-search-button"],
                [data-testid="profile-button"],[data-testid="model-switcher-dropdown-button"],
                [data-testid="composer-plus-btn"],[data-testid="share-chat-button"]),
            :is(header,form:has(#prompt-textarea),form:has(#mobile-composer-prompt))
                button:is([aria-haspopup="menu"],[aria-label="添加文件等"],[aria-label="Add files and more" i])
            """#
        case .gemini:
            actions = #"""
            :is(bard-sidenav, mat-sidenav, mat-drawer, side-navigation, [data-test-id="side-nav"])
                :is(a[href="/app"], [data-test-id="new-chat-button"], [data-test-id="search-button"],
                     [data-test-id="mobile-open-settings"] button, [data-test-id="desktop-open-settings"] button,
                     sidenav-mavatar-footer button),
            :is(input-area-v2, input-area, bard-mode-switcher, model-selector, toolbox-drawer)
                button[aria-haspopup="menu"],
            button:is([data-test-id="mode-switcher-button"], [data-test-id="bard-mode-menu-button"], [data-test-id="tools-menu-button"],
                [data-test-id="upload-file-button"], [data-test-id="share-button"])
            """#
        case .claude:
            actions = #"""
            :is(aside,nav,[data-testid="menu-sidebar"],[data-testid="sidebar"])
                :is(a[href="/new"]:not(header *, [role="banner"] *, [data-header-wordmark],
                     [aria-label*="Claude" i],[aria-label*="Home" i],
                     [data-testid*="logo" i],[data-testid*="wordmark" i],:has(svg:only-child,img:only-child)),
                     a[href="/search"], button[data-testid="new-chat"],
                     button[data-testid="user-menu-button"],button[data-testid="search-button"]),
            :is([data-testid="model-selector-dropdown"], [data-testid="chat-actions-dropdown"],
                [data-testid="add-content-button"], [data-testid="share-button"]),
            :is(header,form:has([contenteditable="true"])) button[aria-haspopup="menu"]
            """#
        }
        return underlay + #"""

        /* Skip ordinary history text and icons before testing complex action
           selectors. :where keeps the site's cascade unchanged. */
        :root :where(button,a[href],[data-testid],[data-test-id],[data-octane-navigation-item],[data-mobile-auth-entry-point]):is(
            \#(actions),
            :is(dialog,[role="dialog"],[role="alertdialog"],.mat-mdc-dialog-surface)
                :is(footer, [data-slot="dialog-footer"], [mat-dialog-actions], .mat-mdc-dialog-actions) button,
            :is(dialog,[role="dialog"],[role="alertdialog"]) button:is([data-slot="dialog-close"],
                [aria-label="Close" i],[aria-label="关闭"],[aria-label="關閉"],[aria-label="閉じる"]),
            [role="dialog"] button[data-w-component="button"]
        ):not(\#(sliderParts),:disabled,[aria-disabled="true"],[role^="menuitem"],[role="option"],
              [type="submit"],[data-variant="destructive"],[data-variant="primary"],[data-variant="danger"],
              [role="menu"] *,[role="listbox"] *,[role="menuitem"] *,[aria-pressed="true"])\#(exclusions) {
            color: var(--riai-ink) !important;
            border-radius: 999px !important;
            border-color: transparent !important;
            background: linear-gradient(170deg, light-dark(#ffffff78,#ffffff12), transparent 66%),
                var(--riai-control) !important;
            box-shadow: var(--riai-rim) !important;
            &:is(:hover,:focus-visible,[aria-expanded="true"]) {
                background-color: color-mix(in srgb, var(--riai-accent) 15%, var(--riai-control)) !important;
            }
            &:active {
                background-color: color-mix(in srgb, var(--riai-accent) 26%, var(--riai-control)) !important;
            }
        }
        """#
    }

    // Angular CDK can use an HTML popover as a viewport-sized positioning
    // box. Only its menu gets glass, including during the opening transition.
    private static let surface = #"""
    :where(dialog,[role],[aria-modal],[popover],[data-sonner-toast],[data-slot],[data-side],[data-testid],
        [data-radix-menu-content],[data-radix-select-content],.mat-mdc-menu-panel,.mat-mdc-select-panel,
        .mat-mdc-dialog-surface,.mat-mdc-tooltip-surface):is(
        dialog, [role="dialog"], [role="alertdialog"], [aria-modal="true"],
        [role="menu"], [role="tooltip"], [popover], [data-sonner-toast],
        [data-slot="popover-content"], [data-slot="hover-card-content"], [data-slot="dropdown-menu-content"],
        [data-slot="select-content"], [data-slot="context-menu-content"], [data-slot="dialog-content"],
        .mat-mdc-menu-panel, .mat-mdc-select-panel, .mat-mdc-dialog-surface, .mat-mdc-tooltip-surface,
        [data-radix-menu-content], [data-radix-select-content], [data-testid="model-switcher-dropdown"],
        [data-base-ui-portal] [data-base-ui-focusable][data-side],
        [data-radix-popper-content-wrapper] > [data-side],
        [data-base-ui-portal] [role="listbox"],
        [role="listbox"]:is([data-side], [data-open], [data-state="open"])
    ):not([role="presentation"], [data-grok-overlay], [data-dialog-overlay],
           [data-base-ui-focus-guard], [data-base-ui-portal],
           :is([data-base-ui-portal], [data-radix-popper-content-wrapper]) [role="menu"]:not(:has(> *)),
           [data-base-ui-focusable][data-side]:not([role]):has(> [role="menu"]),
           [data-radix-popper-content-wrapper] > [data-side]:not([role]):has(> [role="menu"]),
           .cdk-overlay-container, .cdk-overlay-connected-position-bounding-box, .cdk-global-overlay-wrapper,
           .cdk-overlay-backdrop, .cdk-overlay-popover, .cdk-overlay-pane,
           :is([role="dialog"],[role="alertdialog"],[role="tooltip"]):has(.mat-mdc-dialog-surface, .mat-mdc-tooltip-surface),
           [role="dialog"]:has(nav a[href^="/c/"],nav [data-octane-navigation-item="new_chat"],#ds-sidebar),
           :is(dialog,[role="dialog"]):has(> [data-slot="dialog-content"]),
           .cdk-visually-hidden, .cdk-visually-hidden [role="tooltip"],
           [popover]:not(dialog,[role="dialog"],[role="alertdialog"]):has(
               .cdk-overlay-pane, [role="menu"], [role="dialog"], [role="alertdialog"],
               [role="listbox"], [role="tooltip"], [data-slot="popover-content"]
           ),
           :is(dialog, [role="dialog"], [role="menu"], [popover]) [role="listbox"])
    """#

    private static func popups(for service: AIService) -> String {
        // Base UI can start closing the positioner before unmounting its menu.
        // Restrict ancestor checks to the portal so other menus stay active.
        let closing = service == .chatGPT ? #"""
        :not(\#(chatAccountDialog),\#(chatAccountDialog) *,
             [data-state="closed"],[data-closed],[data-ending-style],[hidden],
             [role="menu"]:empty,[data-base-ui-focusable]:empty,
             :is([data-base-ui-portal], [data-base-ui-portal] *):is([data-ending-style],[data-closed],[data-state="closed"]) *,
             [data-radix-popper-content-wrapper] [data-state="closed"] *)
        """# : ""
        let popup = surface + closing
        return #"""
        /* Match the surface, not its portal, focus guards, backdrop or positioning
           wrapper. A list of results inside a dialog shares the dialog's glass. */
        :root \#(popup) {
            background: var(--riai-popup-fill) !important;
            -webkit-backdrop-filter: var(--riai-blur) !important;
            backdrop-filter: var(--riai-blur) !important;
            border-color: light-dark(#00000014, #ffffff21) !important;
            border-radius: var(--riai-popup-radius, 18px) !important;
            box-shadow: var(--riai-popup-shadow) !important;
        }
        :is(dialog, [role="dialog"], [role="alertdialog"]) { --riai-popup-radius: 24px; }
        [role="tooltip"], .mat-mdc-tooltip-surface {
            --riai-popup-radius: 10px;
            color: var(--riai-ink) !important;
        }
        /* Let the site own menu and dialog transitions. In particular, do
           not match every popup selector again to force entry opacity. */
        @media (prefers-reduced-motion: reduce) {
            #app-sidebar, #app-sidebar > div:first-child:has(> header) {
                transition-duration: 0s !important;
            }
        }
        """#
    }

    // Model headers can be siblings of the slider, outside its track.
    private static let slider = #"""
    [role="slider"], input[type="range"], [data-slot*="slider"]
    """#

    private static let sliderMenu = #"""
    :is([role="menu"], [data-radix-menu-content], .mat-mdc-menu-panel,
        [data-slot="popover-content"], [data-slot="dropdown-menu-content"]):has(\#(slider))
    """#

    // Keep :has inside :is when excluding descendants. A bare :has(...) *
    // inside :not makes WebKit restyle the history on unrelated mutations.
    // The inherited markers invalidate existing siblings when the container
    // really changes, even when the highlighted item itself hasn't changed.
    private static let sliderParts = #"""
    \#(slider),
    [role="slider"] *, [data-slot*="slider"] *,
    :has(\#(slider)),
    :is(\#(sliderMenu)) *
    """#

    private static let menuItems = #"""
    \#(sliderMenu) { --riai-slider-menu: 1; }
    :is([role="menu"], [data-radix-menu-content], .mat-mdc-menu-panel) [role^="menuitem"]:not(\#(sliderParts)) {
        border-radius: 10px !important;
    }
    :is([role="menu"], [data-radix-menu-content], .mat-mdc-menu-panel) [role^="menuitem"]:is(:hover, :focus-visible, [data-highlighted]):not(\#(sliderParts), [aria-disabled="true"], :disabled, :has([aria-selected="true"],[aria-checked="true"])) {
        background-color: color-mix(in srgb, var(--riai-accent) 15%, transparent) !important;
    }
    """#

    private static let shellControl = #"""
    if (location.origin !== 'https://grok.com') return;
    const panel = document.getElementById('app-sidebar');
    const shell = panel?.closest('[data-app-shell]') ?? document.querySelector('[data-app-shell]') ?? document;
    const chrome = shell.querySelector('[data-leading-chrome]');
    const enabled = button => !button.matches(':disabled,[aria-disabled=true]') &&
        !button.closest('[inert],[aria-hidden=true]');
    const available = button => enabled(button) && button.getClientRects().length &&
        getComputedStyle(button).visibility === 'visible';
    """#

    private static let sidebarClick = #"""
    // Exempt just the candidates from our display rule during this JS task.
    // Disabling the entire sheet invalidates styles throughout long conversations.
    const inReply = el => el.closest('\#(replyContent)');
    const measureControls = (candidates, read) => {
        candidates = candidates.filter(el => !inReply(el));
        for (const el of candidates) el.setAttribute('data-riai-measure','');
        try { return read(candidates); }
        finally { for (const el of candidates) el.removeAttribute('data-riai-measure'); }
    };
    // Reuse only a two-way switch. Drawer openers
    // and close buttons can coexist, so always resolve those from the page.
    const stable = 'button:is([aria-controls="app-sidebar"],[aria-keyshortcuts~="Meta+B"],' +
        '[data-testid="sidebar-toggle"],[data-testid="sidebar-toggle-button"],[data-testid="toggle-sidebar"],' +
        '[data-test-id="side-nav-menu-button"],[data-test-id="side-nav-toggle-button"],[data-sidebar-toggle])';
    const reusable = button => !button.closest('aside,dialog,[role=dialog]') &&
        (button.matches(stable) || (innerWidth >= 768 &&
            button.matches('button[aria-controls~="ds-sidebar"]:not([data-testid],[aria-label])')));
    const visible = el => {
        if (!el || el.closest('[inert],[hidden]') || el.parentElement?.closest('[aria-hidden=true]')) return false;
        const box = el.getBoundingClientRect();
        return box.width > 0 && box.height > 0 && box.left < innerWidth && box.right > 0 &&
            box.top < innerHeight && box.bottom > 0 && getComputedStyle(el).visibility === 'visible';
    };
    // Scope style invalidation to the panel. A drawer that has not yet
    // mounted still needs the document fallback for its first transition.
    const motionPanel = button => {
        const id = button.getAttribute('aria-controls');
        const linked = id && document.getElementById(id);
        if (linked && linked.matches(panelSelector)) return linked;
        return button.closest(panelSelector) || document.querySelector(panelSelector) || document.documentElement;
    };
    const clickSidebar = (button, target = motionPanel(button)) => {
        clearTimeout(motionTimer);
        if (motionTarget !== target) {
            motionTarget?.removeAttribute('data-riai-toggling');
            motionTarget = target;
            target.setAttribute('data-riai-toggling','');
        }
        motionTimer = setTimeout(stopMotion, 380);
        if (recentControl?.button.deref() !== button) {
            recentControl = reusable(button) ? {
                button:new WeakRef(button), panel:new WeakRef(target),
                page:location.href, width:innerWidth, height:innerHeight
            } : null;
        }
        button.click();
    };
    if (recentControl) {
        const {button:ref, panel:previous, page, width, height} = recentControl;
        const button = ref.deref();
        const target = previous.deref();
        // Body classes often change on every toggle. Check the actual control
        // and viewport instead of invalidating on unrelated ancestor styles.
        if (button?.isConnected && target?.isConnected && page === location.href &&
            width === innerWidth && height === innerHeight &&
            !inReply(button) && reusable(button) && !button.matches(':disabled,[aria-disabled=true],[aria-hidden=true]') &&
            !document.querySelector('dialog[open],[aria-modal=true],[data-testid="close-sidebar-button"],' +
                '[data-testid="sidebar-mobile-close-button"],[data-testid="sidebar-close-button"],' +
                '[data-testid="close-sidebar"],[data-test-id="side-nav-close-button"]') &&
            measureControls([button], () => visible(button))) {
            // If the first click created a drawer, move the fallback marker
            // onto it before starting the next burst.
            const resolved = target === document.documentElement && !motionTarget ? motionPanel(button) : target;
            if (resolved === target) {
                clickSidebar(button, target);
                return true;
            }
        }
        recentControl = null;
    }
    // At most one outstanding action per document. Re-resolve the current
    // control when the site finishes hydrating or unlocks it after a click.
    const waitForControl = find => {
        const page = location.href;
        let pending, timeout;
        const cancel = () => {
            clearTimeout(pending);
            clearTimeout(timeout);
            changes.disconnect();
            removeEventListener('pagehide', cancel);
            signal.removeEventListener('abort', cancel);
            delete globalThis.riaiCancelPendingSidebar;
            return location.href === page;
        };
        const check = (final = false) => {
            clearTimeout(pending);
            pending = null;
            if (location.href !== page) return cancel();
            const button = find();
            if (!button?.isConnected) {
                if (final) cancel();
                return;
            }
            cancel();
            clickSidebar(button);
        };
        const changes = new MutationObserver(() => { pending ??= setTimeout(check, 16); });
        changes.observe(document.documentElement, {subtree:true, childList:true, attributes:true,
            attributeFilter:['disabled','aria-disabled','aria-hidden','hidden','inert','aria-label','aria-controls']});
        globalThis.riaiCancelPendingSidebar = cancel;
        addEventListener('pagehide', cancel);
        signal.addEventListener('abort', cancel);
        timeout = setTimeout(() => check(true), 1200);
        return true;
    };
    """#

    // Desktop rails and narrow drawers can both be mounted. Choose the visible
    // control on demand. A static desktop rail can also be folded with CSS.
    private static let chatGlyphs = ##"use[href$="#ds-minimize"],use[href$="#ds-sidebar"],use[href$="#sidebar-close"],svg[data-icon="panel-left"],svg.lucide-panel-left-close"##
    private static let chatSearch = #"[data-octane-navigation-item="search_chats"],[data-testid="sidebar-search-button"],button[aria-label="搜索聊天"],button[aria-label="Search chats" i]"#

    private static func controlSelector(for service: AIService, directOnly: Bool = false) -> String {
        switch service {
        case .grok:
            return #"[data-leading-chrome] \#(sidebarToggle), button[aria-controls="app-sidebar"], button[aria-expanded]:has(use[href$="-layout-sidebar-left"])"#
        case .chatGPT:
            // The compact drawer may be portalled outside #ds-sidebar. Match
            // its minimize glyph or the icon paired with Search, not the backdrop.
            let direct = #"""
            [aria-controls~="ds-sidebar"], [aria-controls~="stage-slideover-sidebar"],
            [data-testid="sidebar-toggle-button"], [data-testid="open-sidebar-button"], [data-testid="close-sidebar-button"],
            [data-testid="sidebar-close-button"], [data-testid="sidebar-open-button"], [data-testid="sidebar-toggle"],
            button[data-testid="sidebar-button"], button[data-testid="sidebar-mobile-close-button"],
            button[data-sidebar-toggle], button[data-sidebar="trigger"], button[data-slot="sidebar-trigger"]
            """#.replacingOccurrences(of: "\n", with: " ")
            if directOnly { return direct }
            return direct + #"""
            , :is(aside,nav,header,[role="dialog"],#stage-slideover-sidebar,[data-slot="sidebar"]) button:has(\#(chatGlyphs)),
            :is(aside,#ds-sidebar,#stage-slideover-sidebar,[data-slot="sidebar"],[data-testid="sidebar"],
                [role="dialog"]:has(nav)) :is(\#(chatSearch))
                + button:last-child:not([aria-haspopup],[data-testid]):is(:not([aria-label]),
                    [aria-label="Close" i],[aria-label="关闭"],[aria-label="關閉"],[aria-label="閉じる"]):has(svg)
            """#.replacingOccurrences(of: "\n", with: " ")
        case .gemini:
            return #"[data-test-id="side-nav-menu-button"], [data-test-id="side-nav-toggle-button"], [data-test-id="side-nav-sparkle-button"], [data-test-id="side-nav-close-button"], [data-test-id="main-menu-button"]"#
        case .claude:
            return #"[data-testid="sidebar-toggle"], [data-testid="toggle-sidebar"], [data-testid="sidebar-toggle-button"], [data-testid="close-sidebar"], [data-testid="open-sidebar"]"#
        case .lumo:
            return "[data-riai-lumo-sidebar]"
        }
    }

    // Narrow the candidate list before checking translated labels and :has().
    // Running those full selectors against every message action was the bulk
    // of the click cost on long ChatGPT pages. Preserve the original DOM order.
    private static func controlLookup(for service: AIService) -> String {
        let labels = controlLabels(for: service).map { String(reflecting: $0.lowercased()) }.joined(separator: ",")
        let glyphs = service == .chatGPT ? #"""
            const include = button => {
                if (button?.matches('\#(controlSelector(for: .chatGPT))')) found.add(button);
            };
            for (const icon of document.querySelectorAll('\#(chatGlyphs)')) include(icon.closest('button'));
            for (const search of document.querySelectorAll('\#(chatSearch)')) include(search.nextElementSibling);
            """# : ""
        return #"""
        const names = new Set([\#(labels)]);
        const controls = () => {
            const found = new Set(document.querySelectorAll('\#(controlSelector(for: service, directOnly: true))'));
            \#(glyphs)
            for (const el of document.querySelectorAll(':is(button,[role="button"]):is([aria-label],[title])')) {
                if ((names.has(el.getAttribute('aria-label')?.toLowerCase()) ||
                     names.has(el.getAttribute('title')?.toLowerCase())) &&
                    el.matches('\#(namedControls(for: service))')) found.add(el);
            }
            return [...found].sort((a,b) => a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1);
        };
        """#
    }

    private static func toggle(for service: AIService) -> String {
        if service == .grok { return grokToggle }
        return #"""
        \#(sidebarClick)
        const panel = panelSelector;
        if (globalThis.riaiCloseDrawer) {
            globalThis.riaiCloseDrawer(false, true);
            return true;
        }
        if (globalThis.riaiRestoreRail?.()) return true;
        const buttons = 'button, [role="button"]';
        // Prefer stable control identifiers. Also recognise labelled close
        // buttons inside an open drawer, which may be covering the opener.
        const sidebarLabels = [
            /^(?:open|close|toggle|show|hide|expand|collapse) (?:the )?(?:side ?bar|side navigation|navigation menu)$/i,
            /^(?:打开|关闭|展开|收起|切换|隱藏|顯示|開啟|關閉|展開|切換)(?:侧边栏|边栏|侧栏|側邊欄|側欄|側邊列|侧边导航栏)$/,
            /^サイドバーを(?:開く|閉じる|切り替える)$/, /^seitenleiste (?:öffnen|schließen|umschalten)$/i,
            /^(?:abrir|cerrar|alternar) (?:la )?barra lateral$/i, /^(?:öppna|stäng|visa|dölj) sidofält(?:et)?$/i,
            /^(?:άνοιγμα|κλείσιμο) πλαϊνής (?:στήλης|γραμμής)$/i
        ];
        const inDrawer = button => button.closest(panel) || button.closest('aside,[role=dialog],dialog');
        let disabled = false;
        const available = button => {
            if (!button || inReply(button) || !visible(button)) return false;
            if (!button.matches(':disabled,[aria-disabled=true]')) return true;
            disabled = true;
            return false;
        };
        const findControl = () => measureControls(controls(), candidates => {
            let opener;
            for (const el of candidates) {
                const button = el.matches(buttons) ? el : el.querySelector(buttons);
                if (!available(button)) continue;
                if (inDrawer(button)) return button;
                opener ??= button;
            }
            if (opener) return opener;
            const fallback = 'button[aria-controls], button[aria-label], [role="button"][aria-label], button[title]';
            for (const button of document.querySelectorAll(fallback)) {
                const id = button.getAttribute('aria-controls');
                const label = (button.getAttribute('aria-label') || button.title || '').trim();
                if (!(id && document.getElementById(id)?.matches(panel)) &&
                    !sidebarLabels.some(pattern => pattern.test(label))) continue;
                if (!available(button) || (button.tabIndex === -1 && !button.querySelector('svg,mat-icon'))) continue;
                if (inDrawer(button)) return button;
                opener ??= button;
            }
            return opener;
        });
        const button = findControl();
        if (button) {
            clickSidebar(button);
            return true;
        }
        if (motionTarget) return waitForControl(findControl);
        \#(service == .chatGPT ? compactChatSidebar : "")
        if (innerWidth < 768) return waitForControl(findControl);
        // The ChatGPT guest desktop ships a fixed history and shortcut rail
        // with permanently disabled buttons. Its controls never unlock on tap.
        \#(service == .chatGPT ? guestDesktopRail : "const guestRail = null;")
        if (disabled && !guestRail) return waitForControl(findControl);
        const panels = guestRail ? [guestRail] : document.querySelectorAll(panel);
        if (!panels.length) return waitForControl(findControl);

        // Some signed-out desktop pages have a permanent rail with no usable
        // switch. Fold only a left-hand rail, never a modal or a mobile drawer.
        if (document.querySelector('[aria-modal=true],dialog[open]')) return false;
        let rail = [...panels].find(el => {
            const rect = el.getBoundingClientRect();
            return available(el) && rect.left >= 0 && rect.left < 40 && rect.width < innerWidth / 2 &&
                rect.height > innerHeight * 0.6 && !el.querySelector('main,[role=main]');
        });
        if (!rail) return false;
        const parent = rail.parentElement;
        if (parent && parent.matches('div') && !parent.querySelector('main,[role=main]') &&
            Math.abs(parent.offsetWidth - rail.offsetWidth) <= 2) rail = parent;
        const width = rail.offsetWidth;
        const floating = ['absolute','fixed'].includes(getComputedStyle(rail).position);
        // ChatGPT's desktop shell offsets its header, main and fixed composer
        // independently. Only lift offsets that actually match the left rail.
        const content = [...document.querySelectorAll('main,[role=main],header,footer')].filter(el => {
            if (rail.contains(el)) return false;
            const rect = el.getBoundingClientRect(), s = getComputedStyle(el);
            return Math.abs(rect.left - width) < 2 && Math.abs(rect.right - innerWidth) < 24 &&
                (Math.abs(parseFloat(s.marginInlineStart) - width) < 2 ||
                 (s.position === 'fixed' && Math.abs(parseFloat(s.left) - width) < 2));
        });
        const desktop = matchMedia('(min-width:768px)');
        const css = foldStyle ??= document.createElement('style');
        const rules = `@media (min-width:768px) {
            [data-riai-fold="closed"] {
                ${floating ? 'translate:-100% 0' : 'margin-inline-start:-' + width + 'px'} !important;
                pointer-events:none !important; visibility:hidden !important;
            }
            [data-riai-fold-content="closed"] {
                margin-inline-start:0 !important; left:0 !important; inline-size:100% !important;
            }
            @media (prefers-reduced-motion:no-preference) {
                [data-riai-fold], [data-riai-fold-content] {
                    transition: translate 210ms, margin-inline-start 210ms, left 210ms, inline-size 210ms, visibility 210ms !important;
                    transition-timing-function:ease-out !important;
                }
            }
        }`;
        const state = value => {
            rail.setAttribute('data-riai-fold', value);
            for (const el of content) el.setAttribute('data-riai-fold-content', value);
        };
        let timer, takeover;
        const reset = () => {
            clearTimeout(timer);
            takeover?.disconnect();
            rail.removeAttribute('data-riai-fold');
            for (const el of content) el.removeAttribute('data-riai-fold-content');
            desktop.removeEventListener('change', reset);
            delete globalThis.riaiRestoreRail;
        };
        if (guestRail) {
            takeover = new MutationObserver(reset);
            for (const el of rail.querySelectorAll('button[aria-controls~="ds-sidebar"]:disabled')) {
                takeover.observe(el, {attributes:true, attributeFilter:['disabled']});
            }
        }
        globalThis.riaiRestoreRail = immediate => {
            if (immediate || !rail.isConnected || !desktop.matches || (guestRail && !guestRail.isConnected)) {
                reset();
                return false;
            }
            clearTimeout(timer);
            if (rail.dataset.riaiFold === 'closed') {
                state('open');
                timer = setTimeout(reset, 250);
            } else { state('closed'); }
            return true;
        };
        desktop.addEventListener('change', reset);
        // The rules are inert without the fold attributes. Reuse them on the
        // next close instead of rebuilding the document's styles twice a cycle.
        if (css.textContent !== rules) css.textContent = rules;
        if (!css.isConnected) {
            css.id = 'riai-fold-style';
            (document.head || document.documentElement).append(css);
        }
        state('closed');
        return true;
        """#
    }

    private static let guestDesktopRail = #"""
    const guestRail = disabled && document.querySelector(
        'aside#ds-sidebar:has([data-mobile-auth-entry-point="sidebar_bottom_unit"]):has(button[aria-controls~="ds-sidebar"]:disabled)'
    );
    """#

    // WebKit can invalidate the entire thread on a composer <br> or SVG
    // replacement when this single selector is wrapped in :is(). Unwrapping
    // preserves specificity, cascade order and the preview's live :empty test.
    private static let chatComposerStyle = #"""
    const preview = '#pending-home-preview:not(:empty)';
    const group = 'home-composer-layout';
    const target = CSS.escape('group-has-[' + preview + ']/' + group + ':invisible');
    const selector = ':where(.' + CSS.escape('group/' + group) + '):has(' + preview + ') .' + target;
    const wrapped = ':is(' + selector + ')';
    const optimizeSheet = sheet => {
        if (!sheet || (sheet.href && new URL(sheet.href).origin !== location.origin)) return false;
        let rules;
        try { rules = sheet.cssRules; } catch { return false; }
        for (const layer of rules) {
            if (layer.name !== 'utilities' || !layer.cssRules) continue;
            // Group variants are near the end of the utilities layer. Avoid
            // materializing thousands of earlier CSS rules and selector strings.
            const entries = layer.cssRules;
            for (let i = entries.length - 1; i >= 0; i--) {
                const rule = entries[i];
                if (rule.selectorText !== wrapped) continue;
                rule.selectorText = selector;
                signal.addEventListener('abort', () => {
                    if (rule.selectorText === selector) rule.selectorText = wrapped;
                }, {once:true});
                return true;
            }
        }
        return false;
    };
    const optimizeComposer = () => {
        for (const sheet of document.styleSheets) {
            if (optimizeSheet(sheet)) return;
        }
        // The chat bundle can load after the landing page. Inspect only new
        // stylesheets, never editor mutations, input events or reply text.
        const head = document.head;
        const onLoad = event => {
            if (event.target instanceof HTMLLinkElement && optimizeSheet(event.target.sheet)) {
                head.removeEventListener('load', onLoad, true);
            }
        };
        head?.addEventListener('load', onLoad, {capture:true, signal});
    };
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', optimizeComposer, {once:true, signal});
    } else optimizeComposer();
    """#

    private static let chatTitleStyle = #"""
    :is(header,#page-header,[role="banner"])
      :is([data-testid="conversation-title"],[data-testid="conversation-title-button"],[data-testid="chat-title"],
          button[aria-haspopup="menu"]:has([data-testid="conversation-title"],[data-testid="chat-title"])
      ):not(nav *,aside *,article *) { display: none !important; }
    """#

    // The drawer may open many times without navigating. Keep its inactive
    // rules in the existing controls sheet even when glass is turned off.
    private static let compactDrawerStyle = #"""
    @media(max-width:767px) {
        aside#ds-sidebar[data-riai-drawer="open"]:not([inert]) {transform:none!important}
        @media(prefers-reduced-motion:no-preference) {
            aside#ds-sidebar[data-riai-drawer] {transition:transform 210ms ease-out!important}
        }
    }
    """#

    // ChatGPT's lightweight shell can render active navigation links in an
    // offscreen drawer while leaving the header button disabled. Dismiss
    // the temporary drawer when the website takes ownership or the size changes.
    private static let compactChatSidebar = #"""
    if (innerWidth < 768 && !document.querySelector('[aria-modal=true],dialog[open]')) {
        const opener = document.querySelector('header button[aria-controls~="ds-sidebar"]:disabled');
        const drawer = document.querySelector('aside#ds-sidebar');
        if (opener && drawer && !inReply(opener) && measureControls([opener], () => opener.getBoundingClientRect().width > 0) &&
            !drawer.closest('[hidden],[aria-hidden=true]') && !drawer.parentElement.closest('[inert]') &&
            drawer.querySelector('a[href]:not([aria-disabled=true])') &&
            getComputedStyle(drawer).position === 'fixed' && drawer.getBoundingClientRect().right <= 1 &&
            drawer.offsetWidth > 0 && drawer.offsetHeight > innerHeight * 0.6) {
            // The lightweight shell can leave its closed, offscreen nav inert.
            // Restore that state on dismissal until the site takes ownership.
            const wasInert = drawer.inert;
            if (wasInert) drawer.inert = false;
            drawer.setAttribute('data-riai-drawer','open');
            const controller = new AbortController();
            const options = {capture:true, signal:controller.signal};
            let timer;
            const reset = () => {
                clearTimeout(timer);
                observer.disconnect();
                if (wasInert && opener.disabled) drawer.inert = true;
                drawer.removeAttribute('data-riai-drawer');
                controller.abort();
                delete globalThis.riaiCloseDrawer;
            };
            const close = globalThis.riaiCloseDrawer = (immediate, toggle) => {
                if (immediate) { reset(); return; }
                if (drawer.dataset.riaiDrawer !== 'open') {
                    if (toggle) { clearTimeout(timer); drawer.setAttribute('data-riai-drawer','open'); }
                    return;
                }
                drawer.setAttribute('data-riai-drawer','closed');
                timer = setTimeout(reset, 250);
            };
            const observer = new MutationObserver(reset);
            observer.observe(opener, {attributes:true, attributeFilter:['disabled']});
            observer.observe(drawer, {attributes:true, attributeFilter:['inert','aria-hidden']});
            matchMedia('(min-width:768px)').addEventListener('change', close, options);
            document.addEventListener('keydown', e => { if (e.key === 'Escape') close(); }, options);
            document.addEventListener('click', e => {
                if (!drawer.contains(e.target)) close();
                else if (e.target.closest('a[href]')) reset();
            }, options);
            return true;
        }
    }
    """#

    private static let grokToggle = #"""
    \#(sidebarClick)
    const findControl = () => {
        \#(shellControl)
        const primary = chrome?.querySelector('\#(sidebarToggle)');
        if (primary && !inReply(primary) && enabled(primary) && measureControls([primary], () => available(primary))) return primary;
        const candidates = [...shell.querySelectorAll('\#(controlSelector(for: .grok))')].filter(enabled);
        return measureControls(candidates, list => list.find(available));
    };
    const button = findControl();
    if (!button) return waitForControl(findControl);
    clickSidebar(button);
    return true;
    """#

    static let search = shellControl + #"""

    const primary = chrome?.querySelector('button[aria-keyshortcuts~="Meta+K"]');
    if (primary && available(primary)) {
        primary.click();
        return;
    }
    const fallback = shell.querySelectorAll(
        'button[aria-keyshortcuts~="Meta+K"],button:has(use[href$="-search"],use[href$="-magnifying-glass"])'
    );
    [...fallback].find(available)?.click();
    """#

    static func newChat(for service: AIService) -> String {
        if service == .grok { return grokNewChat }
        return #"""
        if (!(\#(pageCheck(service)))) return;
        const link = document.querySelector('nav a[href="\#(service.home.path)"], aside a[href="\#(service.home.path)"]');
        if (!link || link.href !== '\#(service.home.absoluteString)' || link.target === '_blank') return false;
        if (link.closest('[inert], [aria-disabled=true]')) return;
        link.click();
        return true;
        """#
    }

    private static let grokNewChat = #"""
    if (location.origin !== 'https://grok.com') return;
    const button = document.querySelector('aside#app-sidebar button[aria-keyshortcuts~="Meta+J"]');
    if (!button) return false;
    if (button.matches(':disabled,[aria-disabled=true]') || button.closest('[inert]')) return;
    button.click();
    return true;
    """#
}
