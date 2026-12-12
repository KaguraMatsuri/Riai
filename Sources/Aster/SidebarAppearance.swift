enum SidebarAppearance {
    static let setEnabled = #"""
    if (location.origin === 'https://grok.com') {
        const style = document.getElementById('riai-sidebar-style');
        if (style) style.media = enabled ? 'all' : 'not all';
    }
    """#

    static func install(enabled: Bool) -> String {
        #"""
        (() => {
            const installStyle = () => {
                if (location.origin !== 'https://grok.com' ||
                    document.getElementById('riai-sidebar-style') || !document.documentElement) return;
                const style = document.createElement('style');
                style.id = 'riai-sidebar-style';
                style.media = \#(enabled ? "'all'" : "'not all'");
                style.textContent = `\#(stylesheet)`;
                (document.head || document.documentElement).append(style);
            };
            installStyle();
            document.addEventListener('DOMContentLoaded', installStyle, {once:true});
        })();
        """#
    }

    private static let stylesheet = #"""
    aside#app-sidebar {
        background-color: color-mix(in srgb, Canvas 94%, CanvasText 6%) !important;
        border-inline-end-color: color-mix(in srgb, CanvasText 14%, transparent) !important;
    }
    #app-sidebar [data-sidebar-item-label] { font-size: 13px !important; }
    #app-sidebar :is(button[draggable], button[data-project-row]) { border-radius: 8px !important; }
    #app-sidebar :is(button[data-project-row], button[aria-keyshortcuts="Meta+J"]) svg {
        color: var(--riai-system-accent, AccentColor);
    }
    #app-sidebar button[draggable]:not(:has(svg))::before {
        content: '';
        flex: 0 0 14px;
        width: 14px;
        height: 14px;
        margin-inline-end: 8px;
        background: var(--riai-system-accent, AccentColor);
        mask: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'%3E%3Cpath d='M5 12h-2a1.5 1.5 0 0 1-1.5-1.5v-7A1.5 1.5 0 0 1 3 2h10a1.5 1.5 0 0 1 1.5 1.5v7A1.5 1.5 0 0 1 13 12H8l-3 2.5z' fill='none' stroke='black' stroke-width='1.25' stroke-linejoin='round'/%3E%3C/svg%3E") center / contain no-repeat;
    }
    #app-sidebar [data-scroll-fade-viewport]::-webkit-scrollbar { width: 6px; }
    #app-sidebar [data-scroll-fade-viewport]::-webkit-scrollbar-thumb {
        background: color-mix(in srgb, CanvasText 40%, transparent);
        background-clip: padding-box;
        border: 1px solid transparent;
        border-radius: 8px;
    }
    #app-sidebar [data-scroll-fade-viewport]::-webkit-scrollbar-track { background: transparent; }
    """#

    private static let shellControl = #"""
    if (location.origin !== 'https://grok.com') return;
    const panel = document.querySelector('aside#app-sidebar');
    const shell = panel?.closest('[data-app-shell]') ?? document.querySelector('[data-app-shell]') ?? document;
    const available = button => !button.matches(':disabled,[aria-disabled=true]') &&
        !button.closest('[inert],[aria-hidden=true]') && button.getClientRects().length &&
        getComputedStyle(button).visibility === 'visible';
    """#

    static let toggle = shellControl + #"""

    const control = [...shell.querySelectorAll('button[aria-controls="app-sidebar"]')].find(available) ??
        [...shell.querySelectorAll('button[aria-expanded]:has(use[href$="-layout-sidebar-left"])')].find(available);
    control?.click();
    """#

    static let search = shellControl + #"""

    const control = [...shell.querySelectorAll(
        'button[aria-keyshortcuts="Meta+K"],button:has(use[href$="-search"],use[href$="-magnifying-glass"])'
    )].find(available);
    control?.click();
    """#
}
