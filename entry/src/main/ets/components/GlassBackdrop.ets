import { GlassSurface } from '../common/Theme';

interface GlassBackdropParams {
  surface: GlassSurface;
  radius: number;
}

// Place underneath the content in a sized Stack. Only the backdrop samples the page.
@Builder
export function glassBackdrop($$: GlassBackdropParams) {
  if ($$.surface.effect !== undefined) {
    Row()
      .width('100%').height('100%')
      .borderRadius($$.radius)
      .backgroundEffect($$.surface.effect)
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no')
  }
  Row()
    .width('100%').height('100%')
    .borderRadius($$.radius)
    .backgroundColor($$.surface.fill)
    .border($$.surface.border)
    .shadow($$.surface.shadow ?? { radius: 0, color: Color.Transparent })
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no')
}
