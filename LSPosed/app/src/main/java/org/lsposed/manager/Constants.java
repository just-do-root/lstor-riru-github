/*
 * This file is part of Vector (Riru) + LSPosed manager.
 * Based on LSPosed (c) 2021 LSPosed Contributors, GPL-3.0. Modified by Claude (Anthropic).
 */
package org.lsposed.manager;

import android.os.IBinder;

import org.lsposed.manager.receivers.LSPManagerServiceHolder;

/** Called reflectively by Vector's ParasiticManagerHooker: Constants.setBinder(IBinder). */
public class Constants {
    public static boolean setBinder(IBinder binder) {
        LSPManagerServiceHolder.init(binder);
        return LSPManagerServiceHolder.getService() != null && binder.isBinderAlive();
    }
}
