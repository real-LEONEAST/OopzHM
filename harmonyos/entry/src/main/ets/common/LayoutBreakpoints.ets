export type WindowWidthClass = 'compact' | 'medium' | 'expanded';
export type DesktopCallBarLayout = 'inline' | 'compact' | 'stacked';

const DESKTOP_SPLIT_WIDTH = 600;
const TABLET_SPLIT_WIDTH = 640;
const EXPANDED_WIDTH = 840;
const SHORT_VIEWPORT = 360;
const SHORT_CHAT_VIEWPORT = 264;
const MIN_CHAT_NAVIGATION_HEIGHT = 168;

export const MOBILE_DOMAIN_RAIL_WIDTH = 56;

export interface WindowLayout {
  readonly widthClass: WindowWidthClass;
  readonly compactHeight: boolean;
  readonly splitChannels: boolean;
  readonly domainRailWidth: number;
  readonly channelPaneWidth: number;
  readonly desktopCallBar: DesktopCallBarLayout;
  readonly compactChat: boolean;
  readonly hideChatNavigation: boolean;
}

// Width and height are the usable viewport in vp, including the current keyboard inset.
export function resolveWindowLayout(deviceType: string, contentWidth: number, contentHeight: number): WindowLayout {
  const desktop = deviceType === '2in1';
  const splitWidth = desktop ? DESKTOP_SPLIT_WIDTH : TABLET_SPLIT_WIDTH;
  const widthClass: WindowWidthClass = contentWidth >= EXPANDED_WIDTH ? 'expanded' :
    (contentWidth >= splitWidth ? 'medium' : 'compact');
  const compactHeight = contentHeight > 0 && contentHeight < SHORT_VIEWPORT;
  const splitChannels = (desktop || deviceType === 'tablet') && widthClass !== 'compact';
  const domainRailWidth = splitChannels && widthClass === 'expanded' ? (desktop ? 64 : MOBILE_DOMAIN_RAIL_WIDTH) : 0;
  const channelPaneWidth = splitChannels ? (widthClass === 'expanded' ? 224 : 208) : 0;

  // Leave room for the call summary, all route controls and, with the rail folded, account and settings.
  const mainWidth = contentWidth - domainRailWidth - channelPaneWidth;
  const fullCallBarWidth = domainRailWidth > 0 ? 430 : 506;
  const desktopCallBar: DesktopCallBarLayout = mainWidth >= fullCallBarWidth ? 'inline' :
    (compactHeight && mainWidth >= 392 ? 'compact' : 'stacked');

  return {
    widthClass: widthClass,
    compactHeight: compactHeight,
    splitChannels: splitChannels,
    domainRailWidth: domainRailWidth,
    channelPaneWidth: channelPaneWidth,
    desktopCallBar: desktopCallBar,
    compactChat: contentHeight > 0 && contentHeight < (desktop ? SHORT_VIEWPORT : SHORT_CHAT_VIEWPORT),
    hideChatNavigation: contentHeight > 0 && contentHeight < (desktop ? SHORT_CHAT_VIEWPORT : MIN_CHAT_NAVIGATION_HEIGHT)
  };
}
