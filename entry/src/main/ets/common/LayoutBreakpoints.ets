export type WindowWidthClass = 'compact' | 'medium' | 'expanded';

const DESKTOP_SPLIT_WIDTH = 600;
const TABLET_SPLIT_WIDTH = 640;
const EXPANDED_WIDTH = 840;
const SHORT_VIEWPORT = 360;
const SHORT_CHAT_VIEWPORT = 264;
const MIN_CHAT_NAVIGATION_HEIGHT = 168;

export const MOBILE_DOMAIN_RAIL_WIDTH = 56;

// The dock occupies its own row. Only the fade extends into the scroll viewport,
// so scroll content reserves the fade, never another copy of the dock or inset.
export class BottomBarLayout {
  static readonly tabHeight: number = 42;
  static readonly tabPadding: number = 4;
  static readonly capsuleHeight: number = BottomBarLayout.tabHeight + 2 * BottomBarLayout.tabPadding;
  static readonly miniCallHeight: number = 40;
  static readonly miniCallGap: number = 8;
  static readonly topGap: number = 6;
  static readonly fadeHeight: number = 20;

  static bottomPadding(contentBottom: number): number {
    return Math.max(12, contentBottom);
  }

  static height(contentBottom: number, miniCall: boolean): number {
    return BottomBarLayout.topGap + BottomBarLayout.capsuleHeight + BottomBarLayout.bottomPadding(contentBottom) +
      (miniCall ? BottomBarLayout.miniCallHeight + BottomBarLayout.miniCallGap : 0);
  }
}

export interface WindowLayout {
  readonly widthClass: WindowWidthClass;
  readonly compactHeight: boolean;
  readonly splitChannels: boolean;
  readonly domainRailWidth: number;
  readonly channelPaneWidth: number;
  readonly compactComposer: boolean;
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

  return {
    widthClass: widthClass,
    compactHeight: compactHeight,
    splitChannels: splitChannels,
    domainRailWidth: domainRailWidth,
    channelPaneWidth: channelPaneWidth,
    compactComposer: !desktop && widthClass === 'compact',
    compactChat: contentHeight > 0 && contentHeight < (desktop ? SHORT_VIEWPORT : SHORT_CHAT_VIEWPORT),
    hideChatNavigation: contentHeight > 0 && contentHeight < (desktop ? SHORT_CHAT_VIEWPORT : MIN_CHAT_NAVIGATION_HEIGHT)
  };
}
