//! Ce que seul macOS sait donner : ses couleurs, ses symboles, et l'espace Display P3 de la fenêtre.
use super::look::{System, Weight};
use super::symbols::Mask;
use eframe::wgpu::rwh::{HasWindowHandle, RawWindowHandle};
use objc2::AnyThread;
use objc2::rc::Retained;
use objc2_app_kit::*;
use objc2_core_foundation::CFEqual;
use objc2_core_graphics::{CGColorSpace, kCGColorSpaceDisplayP3};
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
use objc2_quartz_core::{CALayer, CAMetalLayer};

/// En thème sombre, comme l'app (`preferredColorScheme(.dark)`).
pub fn system_colors() -> Option<System> {
    // SAFETY : constantes et classes d'AppKit, appelées comme documenté.
    unsafe {
        let dark = NSAppearance::appearanceNamed(NSAppearanceNameDarkAqua)?;
        #[allow(deprecated)]
        let before = NSAppearance::currentAppearance();
        #[allow(deprecated)]
        NSAppearance::setCurrentAppearance(Some(&dark));
        let read = |c: Retained<NSColor>| {
            let c = c.colorUsingColorSpace(&NSColorSpace::sRGBColorSpace())?;
            let mut v = [0.0f64; 4];
            let p = v.as_mut_ptr();
            c.getRed_green_blue_alpha(p, p.add(1), p.add(2), p.add(3));
            Some(v.map(|x| x as f32))
        };
        let all = (|| {
            Some(System {
                window: read(NSColor::windowBackgroundColor())?,
                editing: read(NSColor::controlBackgroundColor())?,
                primary: read(NSColor::labelColor())?,
                secondary: read(NSColor::secondaryLabelColor())?,
                gray: read(NSColor::systemGrayColor())?,
                red: read(NSColor::systemRedColor())?,
                cyan: read(NSColor::systemCyanColor())?,
                purple: read(NSColor::systemPurpleColor())?,
                accent: read(NSColor::controlAccentColor())?,
            })
        })();
        #[allow(deprecated)]
        NSAppearance::setCurrentAppearance(before.as_deref());
        all
    }
}

/// Un SF Symbol en opacités, `scale` pixels par point.
pub fn symbol(name: &str, size: f64, weight: Weight, scale: usize) -> Option<Mask> {
    // SAFETY : le tampon lu appartient à `rep`, qui vit jusqu'à la fin, et ses dimensions sont celles demandées.
    unsafe {
        let weight = match weight {
            Weight::Light => NSFontWeightLight,
            Weight::Regular => NSFontWeightRegular,
            Weight::Medium => NSFontWeightMedium,
            Weight::Semibold => NSFontWeightSemibold,
            Weight::Bold => NSFontWeightBold,
        };
        let image = NSImage::imageWithSystemSymbolName_accessibilityDescription(&NSString::from_str(name), None)?;
        let config = NSImageSymbolConfiguration::configurationWithPointSize_weight(size, weight);
        let image = image.imageWithSymbolConfiguration(&config)?;
        let points = image.size();
        let (w, h) = ((points.width * scale as f64).ceil(), (points.height * scale as f64).ceil());
        let (width, height) = (w as usize, h as usize);
        let rep = NSBitmapImageRep::initWithBitmapDataPlanes_pixelsWide_pixelsHigh_bitsPerSample_samplesPerPixel_hasAlpha_isPlanar_colorSpaceName_bytesPerRow_bitsPerPixel(
            NSBitmapImageRep::alloc(), std::ptr::null_mut(), width as isize, height as isize, 8, 4, true, false,
            NSDeviceRGBColorSpace, width as isize * 4, 32,
        )?;
        let context = NSGraphicsContext::graphicsContextWithBitmapImageRep(&rep)?;
        NSGraphicsContext::saveGraphicsState_class();
        NSGraphicsContext::setCurrentContext(Some(&context));
        image.drawInRect(NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(w, h)));
        context.flushGraphics();
        NSGraphicsContext::restoreGraphicsState_class();
        let data = rep.bitmapData();
        if data.is_null() {
            return None;
        }
        let bytes = std::slice::from_raw_parts(data, width * height * 4);
        Some(Mask { width, height, alpha: bytes.chunks_exact(4).map(|p| p[3]).collect() })
    }
}

/// Met la surface en Display P3 si elle ne l'est pas ; dit si elle l'est VRAIMENT. wgpu la remet en sRGB à chaque
/// changement de taille : à appeler à chaque image.
pub fn display_p3(window: &impl HasWindowHandle) -> bool {
    fn metal(layer: &CALayer) -> Option<Retained<CAMetalLayer>> {
        // SAFETY : lecture de l'arbre des calques sur le fil principal.
        let below = unsafe { layer.sublayers() };
        below.into_iter().flatten().find_map(|l| l.downcast::<CAMetalLayer>().ok())
    }
    let Ok(h) = window.window_handle() else { return false };
    let RawWindowHandle::AppKit(h) = h.as_raw() else { return false };
    // SAFETY : la poignée vient de la fenêtre vivante qu'on dessine, sur le fil principal.
    let view: &NSView = unsafe { h.ns_view.cast().as_ref() };
    let Some(layer) = view.layer().as_deref().and_then(metal) else { return false };
    // SAFETY : constante de CoreGraphics.
    let Some(p3) = CGColorSpace::with_name(Some(unsafe { kCGColorSpaceDisplayP3 })) else { return false };
    let is = || layer.colorspace().is_some_and(|c| CFEqual(Some(&c), Some(&p3)));
    if !is() {
        layer.setColorspace(Some(&p3));
    }
    is()
}
