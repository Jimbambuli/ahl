package io.github.jimbambuli.ahl.bluetooth;

import android.app.Application;
import android.os.ServiceManager;

/**
 * The stack app's processes (the stack, the observer): each finds the service ahl.bluetooth at the service manager, which
 * starts it with the first who asks (as a lazy service of init) and has the caller wait for it.
 */
public class StackApplication extends Application {
    @Override public void onCreate() {
        super.onCreate();
        Helper.setServiceLookup(() -> ServiceManager.waitForService(Helper.SERVICE));
    }
}
