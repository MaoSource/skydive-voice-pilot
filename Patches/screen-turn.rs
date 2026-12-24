
/// Asks iOS how the interface is turned. Only used for wide screenshots.
struct ScreenTurn {
    adapter: tcp::handle::AdapterHandle,
    handshake: RsdHandshake,
    client: Option<idevice::core_device::CoreDeviceServiceClient<Box<dyn idevice::ReadWrite>>>,
}

impl ScreenTurn {
    const SERVICE: &str = "com.apple.coredevice.deviceinfo";
    const LIMIT: Duration = Duration::from_millis(800);

    fn new(adapter: tcp::handle::AdapterHandle, handshake: RsdHandshake) -> Self {
        landscape::set(landscape::Turn::Upright);
        Self { adapter, handshake, client: None }
    }

    /// Record the turn for an image that is about to be published.
    async fn note(&mut self, image: crate::png::PngDimensions) {
        landscape::set(if image.width <= image.height {
            landscape::Turn::Upright
        } else {
            match tokio::time::timeout(Self::LIMIT, self.read()).await {
                Ok(Some(turn)) => turn,
                // Never reuse a connection with an answer still on its way.
                _ => { self.client = None; landscape::Turn::Unknown }
            }
        });
    }

    async fn read(&mut self) -> Option<landscape::Turn> {
        if self.client.is_none() {
            let port = self.handshake.services.get(Self::SERVICE)?.port;
            let stream = self.adapter.connect_to_service_port(port).await.ok()?;
            self.client = Some(idevice::core_device::CoreDeviceServiceClient::new(stream).await.ok()?);
        }
        let info = self.client.as_mut()?
            .invoke_with_plist("com.apple.coredevice.feature.getdisplayinfo", plist::Dictionary::new())
            .await.ok()?;
        main_display_turn(&info)
    }
}

fn main_display_turn(info: &plist::Value) -> Option<landscape::Turn> {
    let main = info.as_dictionary()?.get("displays")?.as_array()?.iter()
        .filter_map(plist::Value::as_dictionary)
        .find(|d| d.get("primary").and_then(plist::Value::as_boolean) == Some(true))?;
    Some(landscape::Turn::named(main.get("currentOrientation")?.as_string()?))
}

/// The same touch on the upright phone, or nothing if it must be dropped.
fn upright_touch(intent: TouchIntent, finger: &mut landscape::Finger, on_car: bool) -> Option<TouchIntent> {
    let (starts, ends) = match intent {
        TouchIntent::Tap { .. } => (true, true),
        TouchIntent::Down { .. } => (true, false),
        TouchIntent::Move { .. } => (false, false),
        TouchIntent::Up { .. } | TouchIntent::Cancel => (false, true),
    };
    let turn = finger.turn(starts, ends, on_car)?;
    Some(match intent {
        TouchIntent::Tap { x, y } => { let (x, y) = turn.point(x, y)?; TouchIntent::Tap { x, y } }
        TouchIntent::Down { x, y } => { let (x, y) = turn.point(x, y)?; TouchIntent::Down { x, y } }
        TouchIntent::Move { x, y } => { let (x, y) = turn.point(x, y)?; TouchIntent::Move { x, y } }
        TouchIntent::Up { x, y } => { let (x, y) = turn.point(x, y)?; TouchIntent::Up { x, y } }
        TouchIntent::Cancel => TouchIntent::Cancel,
    })
}

#[cfg(test)]
#[test]
fn touches_follow_the_turned_screen() {
    use landscape::{Finger, Turn, set};
    const MAX: u16 = u16::MAX;
    // Measured on an iPhone: image corner, then the upright phone's corner.
    for (turn, image, phone) in [(Turn::Quarter, (0, 0), (0, MAX)), (Turn::Quarter, (MAX, 0), (0, 0)),
                                 (Turn::ThreeQuarters, (0, 0), (MAX, 0)), (Turn::ThreeQuarters, (MAX, 0), (MAX, MAX)),
                                 (Turn::Upright, (3, 4), (3, 4))] {
        assert_eq!(turn.point(image.0, image.1), Some(phone));
    }
    let mut finger = Finger::default();
    let down = TouchIntent::Down { x: 10, y: 20 };
    let moved = TouchIntent::Move { x: 10, y: 20 };
    let tap = TouchIntent::Tap { x: 10, y: 20 };
    set(Turn::Quarter);
    assert_eq!(upright_touch(tap, &mut finger, false), Some(TouchIntent::Tap { x: 20, y: MAX - 10 }));
    assert_eq!(upright_touch(tap, &mut finger, true), Some(tap)); // CarPlay images are never turned.
    assert_eq!(upright_touch(down, &mut finger, false), Some(TouchIntent::Down { x: 20, y: MAX - 10 }));
    // The screen turning back doesn't make a finger jump, and it always lifts.
    set(Turn::Unknown);
    assert_eq!(upright_touch(moved, &mut finger, false), Some(TouchIntent::Move { x: 20, y: MAX - 10 }));
    assert_eq!(upright_touch(TouchIntent::Cancel, &mut finger, false), Some(TouchIntent::Cancel));
    // Without a known direction, drop the whole contact.
    for intent in [tap, down, moved, TouchIntent::Up { x: 1, y: 2 }] {
        assert_eq!(upright_touch(intent, &mut finger, false), None);
    }
    set(Turn::Upright);

    let display = |primary: bool, turn: &str| plist::Value::Dictionary(plist::Dictionary::from_iter([
        ("primary".to_string(), plist::Value::Boolean(primary)),
        ("currentOrientation".to_string(), plist::Value::String(turn.into())),
    ]));
    let info = |displays| plist::Value::Dictionary(plist::Dictionary::from_iter([
        ("displays".to_string(), plist::Value::Array(displays))]));
    assert_eq!(main_display_turn(&info(vec![display(false, "rot90"), display(true, "rot270")])), Some(Turn::ThreeQuarters));
    assert_eq!(main_display_turn(&info(vec![display(true, "rot0")])), Some(Turn::Unknown));
    assert_eq!(main_display_turn(&info(vec![display(false, "rot90")])), None);
}
