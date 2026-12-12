enum WebAppearance {
    // Use one tinted SVG background for every row. A separate mask per icon
    // was adding work to WebKit hit testing even over the conversation.
    static let update = #"""
    if (location.origin === 'https://grok.com') {
        const style = document.getElementById('riai-glass-style');
        const media = enabled ? 'all' : 'not all';
        if (style && style.media !== media) style.media = media;
        const root = document.documentElement;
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

    static func install(enabled: Bool, accent: String) -> String {
        #"""
        (() => {
            if (location.origin !== 'https://grok.com') return;
            const installStyle = () => {
                if (!document.documentElement || document.getElementById('riai-glass-style')) return;
                const enabled = \#(enabled);
                const color = '\#(accent)';
                const chrome = document.createElement('style');
                chrome.textContent = `\#(pageChrome)`;
                const style = document.createElement('style');
                style.id = 'riai-glass-style';
                style.textContent = `\#(stylesheet)`;
                (document.head || document.documentElement).append(chrome, style);
                \#(update)
            };
            installStyle();
            document.addEventListener('DOMContentLoaded', installStyle, {once:true});
        })();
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

    private static let stylesheet = #"""
    :root {
        --riai-accent: var(--riai-system-accent, #007aff);
        --riai-ink: light-dark(#202024, #f3f3f6);
        --riai-secondary: color-mix(in srgb, var(--riai-ink) 62%, transparent);
        --riai-hover: color-mix(in srgb, var(--riai-ink) 7%, transparent);
        --riai-control: light-dark(rgb(255 255 255 / 56%), rgb(255 255 255 / 10%));
        --riai-rim: inset 0 1px 1px light-dark(#fffe, #fff3),
            inset 0 0 0 0.5px light-dark(#fff9, #fff2), 0 0 0 0.5px #0001, 0 2px 5px #0000000a;
        --riai-blur: saturate(145%) blur(14px);
        --riai-popup-fill: linear-gradient(135deg, light-dark(#ffffff80, #ffffff0d), transparent 45%),
            light-dark(rgb(245 245 248 / 88%), rgb(39 39 44 / 90%));
        --riai-popup-shadow: inset 0 1px 1px light-dark(#fff, #fff3),
            inset 0 0 0 0.5px light-dark(#fffb, #ffffff1f),
            0 1px 4px #00000012, 0 12px 36px light-dark(#14142124, #0006);
    }
    @media (prefers-reduced-transparency: reduce), (prefers-contrast: more) {
        :root {
            --riai-blur: none;
            --riai-popup-fill: light-dark(#fafafa, #29292c);
            --riai-popup-shadow: 0 0 0 1px var(--riai-secondary), 0 6px 18px #0002;
        }
    }

    /* The desktop panel sits next to the conversation. Keep the highlights
       static so scrolling and resizing don't sample a window-height backdrop. */
    :where(aside#app-sidebar) { position: relative; }
    aside#app-sidebar {
        isolation: isolate;
        background: transparent !important;
        border-inline-end-color: transparent !important;
    }
    aside#app-sidebar::before {
        content: "";
        position: absolute;
        inset: 6px 2px 8px 8px;
        z-index: -1;
        pointer-events: none;
        border-radius: 23px;
        background:
            linear-gradient(135deg, light-dark(#ffffff8c, #ffffff10), transparent 28%, transparent 78%, #ffffff0a),
            linear-gradient(165deg, color-mix(in srgb, var(--riai-accent) 9%, transparent),
                transparent 36%, transparent 69%, color-mix(in srgb, var(--riai-accent) 6%, transparent)),
            light-dark(rgb(231 232 237 / 78%), rgb(46 46 51 / 80%));
        box-shadow: inset 0 1px 1px light-dark(#fff, #ffffff38),
            inset 0 0 0 1px light-dark(#ffffff80, #ffffff12),
            0 0 0 0.5px light-dark(#0002, #0006), 0 3px 12px light-dark(#16192312, #0004);
    }
    #app-sidebar > div:first-child:has(> header) {
        box-sizing: border-box;
        padding-inline: 8px 2px;
        padding-bottom: 8px;
    }
    #app-sidebar header { padding-inline-end: 8px !important; }

    /* Keep the original click target for the native toolbar. Collapse its tooltip
       wrapper too, so the remaining search control occupies a single circle. */
    [data-app-shell] [data-leading-chrome] \#(sidebarToggle),
    [data-app-shell] [data-leading-chrome] > span:has(> \#(sidebarToggle):only-child) {
        display: none !important;
    }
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
    #app-sidebar button:is([draggable], [data-project-row]):is([aria-current="page"], [aria-current="true"], [data-selected="true"]),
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

    @media (prefers-reduced-transparency: reduce), (prefers-contrast: more) {
        aside#app-sidebar::before {
            background: light-dark(#ebebef, #29292c);
            box-shadow: inset 0 0 0 1px var(--riai-secondary);
        }
    }

    /* Match the surface, not its portal, focus guards, backdrop or positioning
       wrapper. A list of results inside a dialog shares the dialog's glass. */
    :root :is(
        dialog, [role="dialog"], [role="alertdialog"], [aria-modal="true"],
        [role="menu"], [role="tooltip"], [popover], [data-sonner-toast],
        [data-slot="popover-content"], [data-slot="hover-card-content"],
        [data-base-ui-portal] [data-base-ui-focusable][data-side],
        [data-radix-popper-content-wrapper] > [data-side],
        [data-base-ui-portal] [role="listbox"],
        [role="listbox"]:is([data-side], [data-open], [data-state="open"])
    ):not([role="presentation"], [data-grok-overlay], [data-dialog-overlay],
           [data-base-ui-focus-guard], [data-base-ui-portal],
           :is(dialog, [role="dialog"], [role="menu"], [popover]) [role="listbox"]) {
        background: var(--riai-popup-fill) !important;
        -webkit-backdrop-filter: var(--riai-blur) !important;
        backdrop-filter: var(--riai-blur) !important;
        border-color: light-dark(#00000014, #ffffff21) !important;
        border-radius: var(--riai-popup-radius, 18px) !important;
        box-shadow: var(--riai-popup-shadow) !important;
    }
    :is(dialog, [role="dialog"], [role="alertdialog"]) { --riai-popup-radius: 24px; }
    [role="tooltip"] {
        --riai-popup-radius: 10px;
        color: var(--riai-ink) !important;
    }
    [role="menu"] :is([role="menuitem"], [role="menuitemcheckbox"], [role="menuitemradio"]) {
        border-radius: 10px !important;
    }
    [role="menu"] [role^="menuitem"]:is(:hover, [data-highlighted]):not([aria-disabled="true"], :disabled) {
        background-color: color-mix(in srgb, var(--riai-accent) 15%, transparent) !important;
    }

    /* Keep Grok's transition durations and geometry. In particular, zero
       duration when dragging the divider must stay zero. */
    @media (prefers-reduced-motion: no-preference) {
        #app-sidebar, #app-sidebar > div:first-child:has(> header) {
            transition-timing-function: cubic-bezier(.28, .72, .26, 1) !important;
        }
        :where(#app-sidebar button, [data-leading-chrome] button, [role="menu"] [role^="menuitem"]) {
            transition: background-color 105ms ease-out;
        }
        :where([role="menu"], [role="dialog"], [role="alertdialog"], [role="tooltip"], [popover]) {
            transition: opacity 130ms ease-out;
        }
        @starting-style {
            :where([role="menu"], [role="dialog"], [role="alertdialog"], [role="tooltip"], [popover]) {
                opacity: 0;
            }
        }
    }
    @media (prefers-reduced-motion: reduce) {
        #app-sidebar, #app-sidebar > div:first-child:has(> header) {
            transition-duration: 0s !important;
        }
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

    static let toggle = shellControl + #"""

    const primary = chrome?.querySelector('\#(sidebarToggle)');
    if (primary && enabled(primary) &&
        (document.getElementById('riai-glass-style')?.media === 'all' || available(primary))) {
        primary.click();
        return;
    }
    const fallback = shell.querySelectorAll(
        'button[aria-controls="app-sidebar"],button[aria-expanded]:has(use[href$="-layout-sidebar-left"])'
    );
    [...fallback].find(available)?.click();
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

    static let newChat = #"""
    if (location.origin !== 'https://grok.com') return;
    const button = document.querySelector('aside#app-sidebar button[aria-keyshortcuts~="Meta+J"]');
    if (!button) return false;
    if (button.matches(':disabled,[aria-disabled=true]') || button.closest('[inert]')) return;
    button.click();
    return true;
    """#
}
