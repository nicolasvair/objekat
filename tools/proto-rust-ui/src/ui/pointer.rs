//! La souris pendant un glisser venu d'une autre application. Le système n'envoie alors aucun mouvement à la
//! fenêtre, et winit 0.30 tait la position : on la demande. Rien sous Wayland, qui ne la donne à personne.
use eframe::egui::{Pos2, pos2};
use eframe::wgpu::rwh::{HasWindowHandle, RawWindowHandle};

/// En points, depuis le coin haut gauche du contenu de la fenêtre. `scale` : pixels par point.
#[cfg(target_os = "macos")]
pub fn in_window(window: &impl HasWindowHandle, _scale: f32) -> Option<Pos2> {
    let RawWindowHandle::AppKit(h) = window.window_handle().ok()?.as_raw() else { return None };
    // SAFETY : la poignée vient de la fenêtre vivante qu'on dessine, sur le fil principal.
    let view: &objc2_app_kit::NSView = unsafe { h.ns_view.cast().as_ref() };
    // La vue de winit compte depuis le haut : la conversion retourne l'axe vertical.
    let p = view.convertPoint_fromView(view.window()?.mouseLocationOutsideOfEventStream(), None);
    Some(pos2(p.x as f32, p.y as f32))
}

#[cfg(windows)]
pub fn in_window(window: &impl HasWindowHandle, scale: f32) -> Option<Pos2> {
    use windows_sys::Win32::{Foundation::POINT, Graphics::Gdi::ScreenToClient, UI::WindowsAndMessaging::GetCursorPos};
    let RawWindowHandle::Win32(h) = window.window_handle().ok()?.as_raw() else { return None };
    let mut p = POINT { x: 0, y: 0 };
    // SAFETY : `p` est à nous, et la poignée vient de la fenêtre vivante qu'on dessine.
    let ok = unsafe { GetCursorPos(&mut p) != 0 && ScreenToClient(h.hwnd.get() as _, &mut p) != 0 };
    ok.then(|| pos2(p.x as f32 / scale, p.y as f32 / scale))
}

#[cfg(all(unix, not(target_os = "macos")))]
pub fn in_window(window: &impl HasWindowHandle, scale: f32) -> Option<Pos2> {
    use std::sync::OnceLock;
    use x11rb::{protocol::xproto::ConnectionExt, rust_connection::RustConnection};
    static X11: OnceLock<Option<RustConnection>> = OnceLock::new();
    let id = match window.window_handle().ok()?.as_raw() {
        RawWindowHandle::Xlib(h) => u32::try_from(h.window).ok()?,
        RawWindowHandle::Xcb(h) => h.window.get(),
        _ => return None,
    };
    let x = X11.get_or_init(|| x11rb::connect(None).ok().map(|(c, _)| c)).as_ref()?;
    let p = x.query_pointer(id).ok()?.reply().ok()?;
    Some(pos2(f32::from(p.win_x) / scale, f32::from(p.win_y) / scale))
}
