/*
 * This file is part of Vector (Riru) + LSPosed manager.
 * Based on LSPosed (c) 2021 LSPosed Contributors, GPL-3.0. Modified by Claude (Anthropic).
 */
package org.lsposed.manager.receivers;

import android.os.IBinder;
import android.os.Process;
import android.os.RemoteException;
import android.system.Os;
import android.util.Log;

import org.lsposed.lspd.ILSPManagerService;
import org.lsposed.manager.bridge.VectorManagerAdapter;
import org.matrix.vector.ipc.IManagerService;

/**
 * Receives the binder Vector's hooker passes to {@code Constants.setBinder} and wraps it, so the
 * rest of the unmodified LSPosed UI keeps calling {@link ILSPManagerService}.
 */
public class LSPManagerServiceHolder implements IBinder.DeathRecipient {
    private static final String TAG = "VectorHolder";
    private static LSPManagerServiceHolder holder = null;
    private static ILSPManagerService service = null;

    public static void init(IBinder binder) {
        if (holder == null) {
            holder = new LSPManagerServiceHolder(binder);
        }
    }

    /** Null until a daemon with a matching protocol version has delivered its binder. */
    public static ILSPManagerService getService() {
        return service;
    }

    private LSPManagerServiceHolder(IBinder binder) {
        linkToDeath(binder);
        VectorManagerAdapter adapter = new VectorManagerAdapter(IManagerService.Stub.asInterface(binder));
        if (adapter.isProtocolCompatible()) {
            service = adapter;
        } else {
            Log.e(TAG, "Daemon protocol version does not match this manager build");
        }
    }

    private void linkToDeath(IBinder binder) {
        try {
            binder.linkToDeath(this, 0);
        } catch (RemoteException e) {
            binderDied();
        }
    }

    @Override
    public void binderDied() {
        System.exit(0);
        Process.killProcess(Os.getpid());
    }
}
