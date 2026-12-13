namespace SwayNotificationCenter {
    [GtkTemplate (ui = "/org/erikreider/swaync/ui/control_center.ui")]
    public class ControlCenter : Gtk.ApplicationWindow {
        [GtkChild]
        unowned Gtk.ScrolledWindow window;
        [GtkChild]
        unowned IterBox box;

        private Gtk.GestureClick blank_window_gesture;
        private bool blank_window_down = false;
        private bool blank_window_in = false;

        private Gtk.EventControllerKey key_controller;

        /** Unsorted list of copies of all notifications */
        private List<unowned Widgets.BaseWidget> widgets;
        private const string[] DEFAULT_WIDGETS = { "title", "dnd", "notifications" };

        private string ?monitor_name = null;

        public ControlCenter () {
            Object (css_name: "blankwindow");

            widgets = new List<unowned Widgets.BaseWidget> ();
            widgets.append (notifications_widget);

            if (app.use_layer_shell) {
                if (!GtkLayerShell.is_supported ()) {
                    critical ("GTKLAYERSHELL IS NOT SUPPORTED!");
                    critical ("Swaync only works on Wayland!");
                    critical ("If running wayland session, try running:");
                    critical ("\tGDK_BACKEND=wayland swaync");
                    Process.exit (1);
                }
                GtkLayerShell.init_for_window (this);
                GtkLayerShell.set_namespace (this, "swaync-control-center");
                set_anchor ();
            }

            this.map.connect (() => {
                set_anchor ();

                unowned Gdk.Surface surface = get_surface ();
                if (!(surface is Gdk.Surface)) {
                    warn_if_reached ();
                    return;
                }

                ulong id = 0;
                id = surface.enter_monitor.connect ((monitor) => {
                    surface.disconnect (id);
                    debug ("ControlCenter mapped on monitor: %s",
                           Functions.monitor_to_string (monitor));
                    app.show_blank_windows (monitor);
                });
            });
            this.unmap.connect (() => {
                debug ("ControlCenter un-mapped");
                app.hide_blank_windows ();
            });

            /*
             * Handling of bank window presses (pressing outside of Control Center)
             */
            blank_window_gesture = new Gtk.GestureClick ();
            ((Gtk.Widget) this).add_controller (blank_window_gesture);
            blank_window_gesture.touch_only = false;
            blank_window_gesture.exclusive = true;
            blank_window_gesture.button = Gdk.BUTTON_PRIMARY;
            blank_window_gesture.propagation_phase = Gtk.PropagationPhase.BUBBLE;
            blank_window_gesture.pressed.connect ((n_press, x, y) => {
                // Calculate if the clicked coords intersect the Control Center
                Graphene.Point click_point = Graphene.Point ()
                     .init ((float) x, (float) y);
                Graphene.Rect ?bounds = null;
                window.compute_bounds (this, out bounds);
                blank_window_in = !(bounds != null && bounds.contains_point (click_point));
                blank_window_down = true;
            });
            blank_window_gesture.released.connect ((n_press, x, y) => {
                // Emit released
                if (!blank_window_down) {
                    return;
                }
                blank_window_down = false;
                if (blank_window_in) {
                    set_visibility (false);
                }

                if (blank_window_gesture.get_current_sequence () == null) {
                    blank_window_in = false;
                }
            });
            blank_window_gesture.update.connect ((gesture, sequence) => {
                Gtk.GestureSingle gesture_single = (Gtk.GestureSingle) gesture;
                if (sequence != gesture_single.get_current_sequence ()) {
                    return;
                }
                // Calculate if the clicked coords intersect the Control Center
                double x, y;
                gesture.get_point (sequence, out x, out y);
                Graphene.Point click_point = Graphene.Point ()
                     .init ((float) x, (float) y);
                Graphene.Rect ?bounds = null;
                window.compute_bounds (this, out bounds);
                if (bounds != null && bounds.contains_point (click_point)) {
                    blank_window_in = false;
                }
            });
            blank_window_gesture.cancel.connect (() => {
                blank_window_down = false;
            });

            // Only use release for closing notifications due to Escape key
            // sometimes being passed through to unfucused application
            // Ex: Firefox in a fullscreen YouTube video
            key_controller = new Gtk.EventControllerKey ();
            key_controller.set_propagation_phase (Gtk.PropagationPhase.CAPTURE);
            ((Gtk.Widget) this).add_controller (key_controller);
            key_controller.key_released.connect (key_released_event_cb);
            key_controller.key_pressed.connect (key_press_event_cb);

            add_widgets ();

            // Change output on config reload
            app.config_reload.connect ((old, config) => {
                string monitor_name = config.control_center_preferred_output;
                if (old == null
                    || old.control_center_preferred_output != monitor_name
                    || this.monitor_name != monitor_name) {
                    this.monitor_name = null;
                    set_anchor ();
                }
            });
        }

        private void key_released_event_cb (uint keyval, uint keycode, Gdk.ModifierType state) {
            var focus = this.get_focus ();
            if (focus is Gtk.Editable) {
                if (keyval == Gdk.Key.Escape) {
                    if (!notifications_widget.focus_owning_item (focus)) {
                        this.set_focus (null);
                    }
                    this.set_focus_visible (true);
                }
                return;
            }
            switch (keyval) {
                case Gdk.Key.Escape :
                    if (notifications_widget.expanded_group != null
                        && focus != null
                        && is_widget_or_descendant (focus, notifications_widget.expanded_group)) {
                        notifications_widget.collapse_expanded_group ();
                        this.set_focus_visible (true);
                        return;
                    }
                    this.set_visibility (false);
                    return;
                case Gdk.Key.Caps_Lock :
                    this.set_visibility (false);
                    return;
            }
        }

        private bool key_press_event_cb (uint keyval, uint keycode, Gdk.ModifierType state) {
            Gdk.ModifierType non_shift_mods = state & (
                Gdk.ModifierType.CONTROL_MASK
                | Gdk.ModifierType.ALT_MASK
                | Gdk.ModifierType.SUPER_MASK);

            if (non_shift_mods == 0
                && (keyval == Gdk.Key.Tab
                    || keyval == Gdk.Key.ISO_Left_Tab
                    || keyval == Gdk.Key.KP_Tab)) {
                bool backward = (keyval == Gdk.Key.ISO_Left_Tab)
                    || ((state & Gdk.ModifierType.SHIFT_MASK) != 0);
                return move_tab_focus (backward);
            }

            var focus = this.get_focus ();
            if (focus is Gtk.Editable) {
                return false;
            }

            if (keyval == Gdk.Key.Escape || keyval == Gdk.Key.Caps_Lock) {
                return true;
            }

            if (non_shift_mods == 0) {
                switch (keyval) {
                    case Gdk.Key.D:
                        try {
                            swaync_daemon.toggle_dnd ();
                        } catch (Error e) {
                            critical ("Error: %s\n", e.message);
                        }
                        return true;
                    case Gdk.Key.C:
                        notifications_widget.request_dismiss_all_notifications ();
                        return true;
                }
            }

            if (focus == null || is_widget_or_descendant (focus, notifications_widget)) {
                bool handled = notifications_widget.key_press_event_cb (keyval, keycode, state);
                if (handled) {
                    this.set_focus_visible (true);
                }
                return handled;
            }

            return false;
        }

        private bool is_widget_or_descendant (Gtk.Widget widget, Gtk.Widget ancestor) {
            return widget == ancestor || widget.is_ancestor (ancestor);
        }

        private void collect_widget_tab_stops (Gtk.Widget widget,
                                               ref List<unowned Gtk.Widget> stops) {
            if (!widget.get_visible () || !widget.is_sensitive () || !widget.get_can_focus ()) {
                return;
            }

            if (widget is Widgets.Notifications) {
                var exp = notifications_widget.expanded_group;
                if (exp != null && exp.is_expanded && !exp.dismissed) {
                    exp.collect_header_controls (ref stops);
                }
                var target = notifications_widget.get_active_focus_target ();
                if (target != null) {
                    stops.append (target);
                    var noti = target as Notification;
                    if (noti == null && target is NotificationGroup) {
                        var group = (NotificationGroup) target;
                        if (group.state == NotificationGroupState.SINGLE) {
                            noti = group.get_latest_notification ();
                        }
                    }
                    if (noti != null && !noti.dismissed) {
                        noti.collect_focusable_controls (ref stops);
                    }
                }
                return;
            }

            if (widget is Gtk.Revealer) {
                var revealer = (Gtk.Revealer) widget;
                if (!revealer.get_reveal_child ()) {
                    return;
                }
                var child = revealer.get_child ();
                if (child != null) {
                    collect_widget_tab_stops (child, ref stops);
                }
                return;
            }

            if (widget is Gtk.Stack) {
                var visible_child = ((Gtk.Stack) widget).get_visible_child ();
                if (visible_child != null) {
                    collect_widget_tab_stops (visible_child, ref stops);
                }
                return;
            }

            if (widget is Adw.Carousel) {
                var carousel = (Adw.Carousel) widget;
                if (carousel.n_pages > 0) {
                    uint page_idx = ((uint) Math.round (carousel.position))
                         .clamp (0, carousel.n_pages - 1);
                    var page = carousel.get_nth_page (page_idx);
                    if (page != null) {
                        collect_widget_tab_stops (page, ref stops);
                    }
                }
                return;
            }

            if (widget is Gtk.Button
                || widget is Gtk.Switch
                || widget is Gtk.Scale
                || widget is Gtk.Editable
                || widget is Gtk.Calendar) {
                if (widget.get_focusable ()) {
                    stops.append (widget);
                }
                return;
            }

            for (var child = widget.get_first_child ();
                 child != null;
                 child = child.get_next_sibling ()) {
                collect_widget_tab_stops (child, ref stops);
            }
        }

        private List<unowned Gtk.Widget> collect_tab_stops () {
            List<unowned Gtk.Widget> stops = new List<unowned Gtk.Widget> ();
            for (var child = box.get_first_child ();
                 child != null;
                 child = child.get_next_sibling ()) {
                collect_widget_tab_stops (child, ref stops);
            }
            return stops;
        }

        private void focus_tab_stop (Gtk.Widget target) {
            if (is_widget_or_descendant (target, notifications_widget)) {
                notifications_widget.focus_target (target);
            } else {
                target.grab_focus ();
            }
            var cc_viewport = window.get_child () as Gtk.Viewport;
            if (cc_viewport != null && target.is_ancestor (cc_viewport)) {
                cc_viewport.scroll_to (target, null);
            }
        }

        private bool move_tab_focus (bool backward) {
            List<unowned Gtk.Widget> stops = collect_tab_stops ();
            uint len = stops.length ();
            if (len == 0) {
                return false;
            }

            var current = this.get_focus ();
            int current_idx = -1;
            int idx = 0;
            foreach (unowned Gtk.Widget stop in stops) {
                if (current == stop) {
                    current_idx = idx;
                    break;
                }
                idx++;
            }
            if (current_idx < 0 && current != null) {
                idx = 0;
                foreach (unowned Gtk.Widget stop in stops) {
                    if (is_widget_or_descendant (current, stop)) {
                        current_idx = idx;
                        break;
                    }
                    idx++;
                }
            }

            int next_idx;
            if (current_idx < 0) {
                next_idx = backward ? (int) len - 1 : 0;
            } else {
                next_idx = (current_idx + (backward ? -1 : 1) + (int) len) % (int) len;
            }

            var target = stops.nth_data ((uint) next_idx);
            if (target == null) {
                return false;
            }
            focus_tab_stop (target);
            this.set_focus_visible (true);
            return true;
        }

        /** Adds all custom widgets. Removes previous widgets */
        public void add_widgets () {
            // Remove all widgets
            widgets.foreach ((widget) => {
                if (widget.get_parent () == box) {
                    box.remove (widget);
                }
                // Except for notifications. Otherwise we'd lose notifications
                if (widget is Widgets.Notifications) {
                    return;
                }
                widgets.remove (widget);
            });

            string[] w = ConfigModel.instance.widgets.data;
            if (w.length == 0) {
                w = DEFAULT_WIDGETS;
            }

            // Add the notifications widget if not found in the list
            if (!("notifications" in w)) {
                warning ("Notification widget not included in \"widgets\" config. " +
                         "Using default bottom position");
                w += "notifications";
            }
            bool has_notifications = false;
            foreach (string key in w) {
                // Add the widget if it is valid
                bool is_notifications;
                Widgets.BaseWidget ?widget = Widgets.get_widget_from_key (
                    key, out is_notifications);

                if (is_notifications) {
                    if (has_notifications) {
                        warning ("Cannot have multiple \"notifications\" widgets! Skipping\"%s\"",
                                 key);
                        continue;
                    }
                    has_notifications = true;

                    notifications_widget.reload_config ();

                    // Append the notifications widget to the box in the order of the provided list
                    box.append (notifications_widget);
                    continue;
                }
                if (widget == null) {
                    continue;
                }

                // Note: Copies the value into the linked list
                widgets.append (widget);

                unowned Widgets.BaseWidget cloned_widget = widgets.last ().data;
                box.append (cloned_widget);
            }
        }

        /** Resets the UI positions */
        private void set_anchor () {
            debug ("ControlCenter set_anchor");
            PositionX pos_x = ConfigModel.instance.control_center_positionX;
            if (pos_x == PositionX.NONE) {
                pos_x = ConfigModel.instance.positionX;
            }
            PositionY pos_y = ConfigModel.instance.control_center_positionY;
            if (pos_y == PositionY.NONE) {
                pos_y = ConfigModel.instance.positionY;
            }

            if (app.use_layer_shell) {
                // Set the exlusive zone
                int exclusive_zone = ConfigModel.instance.control_center_exclusive_zone ? 0 : 100;
                GtkLayerShell.set_exclusive_zone (this, exclusive_zone);
                // Grabs the keyboard input until closed
                bool keyboard_shortcuts = ConfigModel.instance.keyboard_shortcuts;
                var mode = keyboard_shortcuts ?
                    GtkLayerShell.KeyboardMode.EXCLUSIVE :
                    GtkLayerShell.KeyboardMode.NONE;
                GtkLayerShell.set_keyboard_mode (this, mode);

                // Set layer
                GtkLayerShell.set_layer (
                    this, ConfigModel.instance.control_center_layer.to_layer ());

                // Set whether the control center should cover the whole screen or not
                bool cover_screen = ConfigModel.instance.layer_shell_cover_screen;
                if (cover_screen) {
                    GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.TOP, cover_screen);
                    GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.LEFT, cover_screen);
                    GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.RIGHT, cover_screen);
                    GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.BOTTOM, cover_screen);
                } else {
                    // Fallback to conventional positioning
                    switch (pos_x) {
                        case PositionX.LEFT :
                            GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.LEFT, true);
                            GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.RIGHT, false);
                            break;
                        case PositionX.CENTER:
                            GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.LEFT, true);
                            GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.RIGHT, true);
                            break;
                        default:
                        case PositionX.RIGHT:
                            GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.LEFT, false);
                            GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.RIGHT, true);
                            break;
                    }
                    if (ConfigModel.instance.fit_to_screen) {
                        GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.TOP, true);
                        GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.BOTTOM, true);
                    } else {
                        switch (pos_y) {
                            default:
                            case PositionY.TOP:
                                GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.TOP, true);
                                GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.BOTTOM, false);
                                break;
                            case PositionY.CENTER:
                                GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.TOP, true);
                                GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.BOTTOM, true);
                                break;
                            case PositionY.BOTTOM:
                                GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.TOP, false);
                                GtkLayerShell.set_anchor (this, GtkLayerShell.Edge.BOTTOM, true);
                                break;
                        }
                    }
                }

                // Set the preferred monitor
                string ?monitor_name = ConfigModel.instance.control_center_preferred_output;
                if (this.monitor_name != null) {
                    monitor_name = this.monitor_name;
                }
                set_monitor (Functions.try_get_monitor (monitor_name));
            }

            // Set the window margins
            window.set_margin_top (ConfigModel.instance.control_center_margin_top);
            window.set_margin_start (ConfigModel.instance.control_center_margin_left);
            window.set_margin_end (ConfigModel.instance.control_center_margin_right);
            window.set_margin_bottom (ConfigModel.instance.control_center_margin_bottom);

            // Anchor window to north/south edges as needed
            Gtk.Align align_x = Gtk.Align.END;
            switch (pos_x) {
                case PositionX.LEFT:
                    align_x = Gtk.Align.START;
                    break;
                case PositionX.CENTER:
                    align_x = Gtk.Align.CENTER;
                    break;
                default:
                case PositionX.RIGHT:
                    align_x = Gtk.Align.END;
                    break;
            }
            Gtk.Align align_y = Gtk.Align.START;
            switch (pos_y) {
                default:
                case PositionY.TOP:
                    align_y = Gtk.Align.START;
                    // Set cc widget position
                    notifications_widget.set_list_is_reversed (false);
                    break;
                case PositionY.CENTER:
                    align_y = Gtk.Align.CENTER;
                    // Set cc widget position
                    notifications_widget.set_list_is_reversed (false);
                    break;
                case PositionY.BOTTOM:
                    align_y = Gtk.Align.END;
                    // Set cc widget position
                    notifications_widget.set_list_is_reversed (true);
                    break;
            }
            // Fit the ControlCenter to the monitor height
            if (ConfigModel.instance.fit_to_screen) {
                align_y = Gtk.Align.FILL;
            }
            // Set the ControlCenter alignment
            window.set_halign (align_x);
            window.set_valign (align_y);

            // Re-set the minimum size
            window.set_propagate_natural_height (
                ConfigModel.instance.control_center_height < 1
                || ConfigModel.instance.fit_to_screen);
            window.set_size_request (ConfigModel.instance.control_center_width,
                                     ConfigModel.instance.control_center_height);
            box.set_size_request (ConfigModel.instance.control_center_width,
                                  ConfigModel.instance.control_center_height);
        }

        public bool toggle_visibility () {
            var cc_visibility = !this.visible;
            set_visibility (cc_visibility);
            return cc_visibility;
        }

        public void set_visibility (bool visibility) {
            if (this.visible == visibility) {
                return;
            }
            // Destroy the wl_surface to get a new "enter-monitor" signal and
            // fixes issues where keyboard shortcuts stop working after clearing
            // all notifications.
            ((Gtk.Widget) this).unrealize ();

            this.set_visible (visibility);

            // Updates all widgets on visibility change
            foreach (var widget in widgets) {
                widget.on_cc_visibility_change (visible);
            }

            if (this.visible) {
                if (this.get_focus () == null) {
                    List<unowned Gtk.Widget> stops = collect_tab_stops ();
                    var first = stops.nth_data (0);
                    if (first != null) {
                        focus_tab_stop (first);
                    }
                }
                add_css_class ("open");
            } else {
                remove_css_class ("open");
            }
            swaync_daemon.emit_subscribe ();
        }

        public inline bool get_visibility () {
            return this.visible;
        }

        public void set_monitor (Gdk.Monitor ?monitor) {
            debug ("Setting monitor for ControlCenter: %s",
                   Functions.monitor_to_string (monitor) ?? "Monitor Picked by Compositor");
            this.monitor_name = monitor == null ? null : monitor.connector;
            GtkLayerShell.set_monitor (this, monitor);
        }
    }
}
