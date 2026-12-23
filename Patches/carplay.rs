// CarPlay is a second display with its own touchscreen. One session drives one
// display. If CarPlay goes away, drop input rather than touch the phone instead.
mod carplay {
    use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU64, Ordering::SeqCst};

    /// iOS uses this name for the CarPlay screen in both capture and input.
    pub(super) const DISPLAY: &str = "VideoStream.Main";
    // Low byte is a display slot. iOS matches on the display name, so any unused
    // slot works; stay clear of the phone's own touchscreen at 0x101.
    const FIRST_SURFACE: u64 = 0x1F0;
    const SURFACES: u64 = 16;

    // Keyboards need their own identifiers, clear of the phone's.
    const FIRST_KEYBOARD: u64 = 0x510;

    static SELECTED: AtomicBool = AtomicBool::new(false);
    static STATUS: AtomicI32 = AtomicI32::new(0);
    static CREATED: AtomicU64 = AtomicU64::new(0);

    /// Choose the display for the active paired session.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_carplay_select(on: bool) {
        STATUS.store(0, SeqCst);
        SELECTED.store(on, SeqCst);
    }

    /// Zero waiting, one receiving CarPlay images, negative not connected.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_carplay_status() -> i32 { STATUS.load(SeqCst) }

    pub(super) fn selected() -> bool { SELECTED.load(SeqCst) }

    pub(super) fn next_surface() -> u64 {
        FIRST_SURFACE + CREATED.fetch_add(1, SeqCst) % SURFACES
    }

    pub(super) fn next_keyboard() -> u64 {
        FIRST_KEYBOARD + CREATED.fetch_add(1, SeqCst) % SURFACES
    }

    #[derive(Clone, Copy, PartialEq, Eq, Debug)]
    pub(super) enum Contact { Tap, Down, Move, End }

    #[derive(Clone, Copy, PartialEq, Eq, Debug)]
    pub(super) enum Route { Phone, Car(u64), Current, Drop }

    #[derive(Default)]
    pub(super) struct Screen {
        surface: Option<u64>,
        keyboard: Option<u64>,
        stale: AtomicBool,
        dropping: AtomicBool,
    }

    impl Screen {
        /// A reconnected CarPlay display needs a newly registered touchscreen.
        pub(super) fn needs_surface(&self) -> bool {
            self.surface.is_none() || self.stale.load(SeqCst)
        }

        pub(super) fn registered(&mut self, surface: Option<u64>, keyboard: Option<u64>) {
            self.surface = surface;
            self.keyboard = keyboard;
            self.stale.store(false, SeqCst);
        }

        pub(super) fn captured(&self) {
            if !selected() { return; }
            if STATUS.swap(1, SeqCst) < 0 { self.stale.store(true, SeqCst); }
        }

        pub(super) fn missing(&self) {
            if selected() { STATUS.store(-1, SeqCst); }
        }

        /// CarPlay's own keyboard, or nothing while CarPlay can't take keys.
        /// Never substitute the phone's: a key there could send a message.
        pub(super) fn keyboard(&self) -> Option<u64> {
            let ready = selected() && STATUS.load(SeqCst) == 1 && !self.stale.load(SeqCst);
            self.keyboard.filter(|_| ready)
        }

        /// Choose a display when a contact starts and keep it until the lift.
        pub(super) fn route(&self, contact: Contact) -> Route {
            match contact {
                Contact::Move if self.dropping.load(SeqCst) => return Route::Drop,
                Contact::End if self.dropping.load(SeqCst) => {
                    self.dropping.store(false, SeqCst);
                    return Route::Drop;
                }
                Contact::Move | Contact::End => return Route::Current,
                Contact::Tap | Contact::Down => self.dropping.store(false, SeqCst),
            }
            if !selected() { return Route::Phone; }
            match self.surface {
                Some(id) if STATUS.load(SeqCst) == 1 && !self.stale.load(SeqCst) => Route::Car(id),
                _ => {
                    self.dropping.store(contact == Contact::Down, SeqCst);
                    Route::Drop
                }
            }
        }
    }

    #[cfg(test)]
    #[test]
    fn input_never_falls_back_to_the_phone() {
        let mut screen = Screen::default();
        assert_eq!(screen.route(Contact::Tap), Route::Phone);
        screen.captured();
        assert_eq!(skydive_carplay_status(), 0);

        skydive_carplay_select(true);
        assert!(screen.needs_surface());
        assert_eq!(screen.route(Contact::Tap), Route::Drop);
        screen.registered(Some(FIRST_SURFACE), Some(FIRST_KEYBOARD));
        assert_eq!(screen.keyboard(), None);
        assert_eq!(screen.route(Contact::Down), Route::Drop);
        screen.captured();
        // The rest of a dropped contact is dropped, even once CarPlay is ready.
        assert_eq!(screen.route(Contact::Move), Route::Drop);
        assert_eq!(screen.route(Contact::End), Route::Drop);
        assert_eq!(screen.route(Contact::Down), Route::Car(FIRST_SURFACE));

        // A contact already down finishes where it started.
        assert_eq!(screen.keyboard(), Some(FIRST_KEYBOARD));
        screen.missing();
        assert_eq!(skydive_carplay_status(), -1);
        assert_eq!(screen.keyboard(), None);
        assert_eq!(screen.route(Contact::Move), Route::Current);
        assert_eq!(screen.route(Contact::End), Route::Current);
        assert_eq!(screen.route(Contact::Tap), Route::Drop);

        // After a reconnect, wait for the replacement touchscreen.
        screen.captured();
        assert!(screen.needs_surface());
        assert_eq!(screen.keyboard(), None);
        assert_eq!(screen.route(Contact::Tap), Route::Drop);
        screen.registered(Some(FIRST_SURFACE + 1), None);
        assert_eq!(screen.keyboard(), None); // Touch still works without a keyboard.
        assert!(!screen.needs_surface());
        assert_eq!(screen.route(Contact::Tap), Route::Car(FIRST_SURFACE + 1));

        screen.registered(Some(FIRST_SURFACE + 1), Some(FIRST_KEYBOARD));
        assert_eq!(screen.keyboard(), Some(FIRST_KEYBOARD));
        skydive_carplay_select(false);
        assert_eq!(screen.keyboard(), None);
        assert_eq!(skydive_carplay_status(), 0);
        assert_eq!(screen.route(Contact::Tap), Route::Phone);
        let first = next_surface();
        assert_ne!(first, next_surface());
        assert!((0..40).all(|_| (0x1F0..0x200).contains(&next_surface())));
    }
}
