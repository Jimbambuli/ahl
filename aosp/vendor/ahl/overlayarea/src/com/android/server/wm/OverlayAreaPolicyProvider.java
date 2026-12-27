package com.android.server.wm;

import static android.view.WindowManager.LayoutParams.TYPE_ACCESSIBILITY_MAGNIFICATION_OVERLAY;
import static android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY;
import static android.view.WindowManager.LayoutParams.TYPE_BASE_APPLICATION;
import static android.view.WindowManager.LayoutParams.TYPE_INPUT_CONSUMER;
import static android.view.WindowManager.LayoutParams.TYPE_INPUT_METHOD;
import static android.view.WindowManager.LayoutParams.TYPE_INPUT_METHOD_DIALOG;
import static android.view.WindowManager.LayoutParams.TYPE_KEYGUARD_DIALOG;
import static android.view.WindowManager.LayoutParams.TYPE_NAVIGATION_BAR;
import static android.view.WindowManager.LayoutParams.TYPE_NAVIGATION_BAR_PANEL;
import static android.view.WindowManager.LayoutParams.TYPE_NOTIFICATION_SHADE;
import static android.view.WindowManager.LayoutParams.TYPE_SEARCH_BAR;
import static android.view.WindowManager.LayoutParams.TYPE_SECURE_SYSTEM_OVERLAY;
import static android.view.WindowManager.LayoutParams.TYPE_STATUS_BAR;
import static android.view.WindowManager.LayoutParams.TYPE_STATUS_BAR_SUB_PANEL;
import static android.view.WindowManager.LayoutParams.TYPE_SYSTEM_DIALOG;
import static android.view.WindowManager.LayoutParams.TYPE_VOLUME_OVERLAY;
import static android.view.WindowManager.LayoutParams.TYPE_WALLPAPER;
import static android.window.DisplayAreaOrganizer.FEATURE_APP_ZOOM_OUT;
import static android.window.DisplayAreaOrganizer.FEATURE_DEFAULT_TASK_CONTAINER;
import static android.window.DisplayAreaOrganizer.FEATURE_HIDE_DISPLAY_CUTOUT;
import static android.window.DisplayAreaOrganizer.FEATURE_IME_PLACEHOLDER;
import static android.window.DisplayAreaOrganizer.FEATURE_ONE_HANDED;
import static android.window.DisplayAreaOrganizer.FEATURE_VENDOR_FIRST;
import static android.window.DisplayAreaOrganizer.FEATURE_WINDOWED_MAGNIFICATION;

import com.android.server.policy.WindowManagerPolicy;
import com.android.server.wm.DisplayAreaPolicyBuilder.Feature;
import com.android.server.wm.DisplayAreaPolicyBuilder.HierarchyBuilder;

import java.util.List;

/**
 * AOSP's display areas (DisplayAreaPolicy.DefaultProvider) and one more on the default display: that of the apps' overlays.
 * The broker (ahl.OverlayArea) gives it the bounds of the desktop's active window, within which WindowManager then lays them out.
 */
public final class OverlayAreaPolicyProvider implements DisplayAreaPolicy.Provider {
    /** ahl.OverlayArea has the same number. */
    static final int FEATURE_APP_OVERLAYS = FEATURE_VENDOR_FIRST;

    @Override
    public DisplayAreaPolicy instantiate(WindowManagerService wms, DisplayContent content, RootDisplayArea root,
            DisplayArea.Tokens imeContainer) {
        if (!content.isDefaultDisplay) return new DisplayAreaPolicy.DefaultProvider().instantiate(wms, content, root, imeContainer);
        WindowManagerPolicy policy = wms.mPolicy;
        HierarchyBuilder all = new HierarchyBuilder(root).setImeContainer(imeContainer).setTaskDisplayAreas(List.of(
                new TaskDisplayArea(wms, "DefaultTaskDisplayArea", FEATURE_DEFAULT_TASK_CONTAINER, false, true)));
        all.addFeature(new Feature.Builder(policy, "WindowedMagnification", FEATURE_WINDOWED_MAGNIFICATION)
                .upTo(TYPE_ACCESSIBILITY_MAGNIFICATION_OVERLAY).except(TYPE_ACCESSIBILITY_MAGNIFICATION_OVERLAY)
                .setNewDisplayAreaSupplier(DisplayArea.Dimmable::new).build());
        all.addFeature(new Feature.Builder(policy, "HideDisplayCutout", FEATURE_HIDE_DISPLAY_CUTOUT).all()
                .except(TYPE_NAVIGATION_BAR, TYPE_NAVIGATION_BAR_PANEL, TYPE_STATUS_BAR, TYPE_NOTIFICATION_SHADE).build());
        all.addFeature(new Feature.Builder(policy, "OneHanded", FEATURE_ONE_HANDED).all()
                .except(TYPE_NAVIGATION_BAR, TYPE_NAVIGATION_BAR_PANEL, TYPE_SECURE_SYSTEM_OVERLAY).build());
        all.addFeature(new Feature.Builder(policy, "AppZoomOut", FEATURE_APP_ZOOM_OUT).upTo(TYPE_VOLUME_OVERLAY)
                .except(TYPE_NAVIGATION_BAR, TYPE_NAVIGATION_BAR_PANEL, TYPE_STATUS_BAR, TYPE_STATUS_BAR_SUB_PANEL,
                        TYPE_NOTIFICATION_SHADE, TYPE_KEYGUARD_DIALOG, TYPE_WALLPAPER).build());
        all.addFeature(new Feature.Builder(policy, "ImePlaceholder", FEATURE_IME_PLACEHOLDER)
                .and(TYPE_INPUT_METHOD, TYPE_INPUT_METHOD_DIALOG).build());
        // the layers of TYPE_PHONE, TYPE_PRIORITY_PHONE, TYPE_APPLICATION_OVERLAY and an app's own TYPE_TOAST, TYPE_SYSTEM_ALERT,
        // TYPE_SYSTEM_OVERLAY and TYPE_SYSTEM_ERROR. The system's of the last four lie higher: its dialogs stay the display's
        all.addFeature(new Feature.Builder(policy, "AppOverlays", FEATURE_APP_OVERLAYS).upTo(TYPE_APPLICATION_OVERLAY)
                .except(TYPE_WALLPAPER, TYPE_BASE_APPLICATION, TYPE_SEARCH_BAR, TYPE_INPUT_CONSUMER, TYPE_SYSTEM_DIALOG).build());
        return new DisplayAreaPolicyBuilder(content.getDisplayId(), all).build(wms);
    }
}
