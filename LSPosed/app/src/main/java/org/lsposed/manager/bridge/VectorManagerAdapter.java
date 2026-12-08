/*
 * This file is part of Vector (Riru) + LSPosed manager.
 *
 * Adapter written by Claude (Anthropic) for the combination of
 *   - the LSPosed manager UI (LSPosed Team, GPL-3.0), and
 *   - the Vector daemon (JingMatrix, GPL-3.0).
 *
 * This program is free software: you can redistribute it and/or modify it under the terms of the
 * GNU General Public License as published by the Free Software Foundation, either version 3 of
 * the License, or (at your option) any later version.
 */
package org.lsposed.manager.bridge;

import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.ResolveInfo;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.util.Log;

import org.lsposed.lspd.ILSPManagerService;
import org.lsposed.lspd.models.Application;
import org.lsposed.lspd.models.UserInfo;
import org.matrix.vector.ipc.DeviceUser;
import org.matrix.vector.ipc.IFrameworkInstallReceiver;
import org.matrix.vector.ipc.IManagerService;
import org.matrix.vector.ipc.ScopeEntry;

import java.io.FileOutputStream;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

import rikka.parcelablelist.ParcelableListSlice;

/**
 * Presents Vector's {@link IManagerService} to the unmodified LSPosed manager UI as the
 * {@link ILSPManagerService} it was written against.
 *
 * <p>Almost every call maps one-to-one. The places where Vector's daemon has no counterpart are
 * documented at the method and are limited to cosmetic or Magisk-specific features.</p>
 */
public final class VectorManagerAdapter extends ILSPManagerService.Stub {
    private static final String TAG = "VectorManagerAdapter";
    private static final int PER_USER_RANGE = 100000;
    private static final int INSTALL_SUCCEEDED = 1;
    private static final int INSTALL_FAILED_INTERNAL_ERROR = -110;

    private final IManagerService vector;

    public VectorManagerAdapter(IManagerService vector) {
        this.vector = vector;
    }

    /** True when the daemon speaks the protocol this adapter was compiled against. */
    public boolean isProtocolCompatible() {
        try {
            return vector.getProtocolVersion() == IManagerService.PROTOCOL_VERSION;
        } catch (RemoteException e) {
            Log.e(TAG, "getProtocolVersion failed", e);
            return false;
        }
    }

    // ---- framework information --------------------------------------------------------------

    @Override
    public String getApi() {
        return "Riru";
    }

    @Override
    public int getXposedVersionCode() throws RemoteException {
        return (int) vector.getFrameworkVersionCode();
    }

    @Override
    public String getXposedVersionName() throws RemoteException {
        // Same string the About page shows for the manager (BuildConfig.VERSION_NAME).
        return org.lsposed.manager.BuildConfig.VERSION_NAME;
    }

    /**
     * The manager compares this with a module's minimum API. Vector implements libxposed API 102
     * and the legacy API (93) side by side; the higher number lets both kinds of module pass.
     */
    @Override
    public int getXposedApiVersion() throws RemoteException {
        return vector.getLibxposedApiVersion();
    }

    @Override
    public boolean systemServerRequested() throws RemoteException {
        return vector.isSystemServerAttached();
    }

    @Override
    public boolean isSepolicyLoaded() throws RemoteException {
        return vector.isSepolicyLoaded();
    }

    @Override
    public boolean dex2oatFlagsLoaded() throws RemoteException {
        return vector.isDex2OatInliningDisabled();
    }

    /** DEX2OAT_* constants have identical values in both AIDL files. */
    @Override
    public int getDex2OatWrapperCompatibility() throws RemoteException {
        return vector.getDex2OatWrapperState();
    }

    // ---- modules and scope -------------------------------------------------------------------

    @Override
    public String[] enabledModules() throws RemoteException {
        List<String> list = vector.getEnabledModules();
        return list == null ? new String[0] : list.toArray(new String[0]);
    }

    @Override
    public boolean enableModule(String packageName) throws RemoteException {
        return vector.setModuleEnabled(packageName, true);
    }

    @Override
    public boolean disableModule(String packageName) throws RemoteException {
        return vector.setModuleEnabled(packageName, false);
    }

    @Override
    public boolean setModuleScope(String packageName, List<Application> scope) throws RemoteException {
        List<ScopeEntry> entries = new ArrayList<>(scope == null ? 0 : scope.size());
        if (scope != null) {
            for (Application app : scope) {
                ScopeEntry e = new ScopeEntry();
                e.packageName = app.packageName;
                e.userId = app.userId;
                entries.add(e);
            }
        }
        return vector.setModuleScope(packageName, entries);
    }

    @Override
    public List<Application> getModuleScope(String packageName) throws RemoteException {
        List<ScopeEntry> entries = vector.getModuleScope(packageName);
        if (entries == null) return null;
        List<Application> out = new ArrayList<>(entries.size());
        for (ScopeEntry e : entries) {
            Application app = new Application();
            app.packageName = e.packageName;
            app.userId = e.userId;
            out.add(app);
        }
        return out;
    }

    // ---- logs --------------------------------------------------------------------------------

    @Override
    public boolean isVerboseLog() throws RemoteException {
        return vector.isVerboseLogEnabled();
    }

    @Override
    public void setVerboseLog(boolean enabled) throws RemoteException {
        vector.setVerboseLogEnabled(enabled);
    }

    @Override
    public ParcelFileDescriptor getVerboseLog() throws RemoteException {
        return vector.getLiveLogPart(true);
    }

    @Override
    public ParcelFileDescriptor getModulesLog() throws RemoteException {
        return vector.getLiveLogPart(false);
    }

    /** Vector never truncates a log in place: "clear" starts a fresh part instead. */
    @Override
    public boolean clearLogs(boolean verbose) throws RemoteException {
        vector.startNewLogPart(verbose);
        return true;
    }

    @Override
    public void getLogs(ParcelFileDescriptor zipFd) throws RemoteException {
        vector.writeBugReport(zipFd);
    }

    // ---- packages and users ------------------------------------------------------------------

    @Override
    public ParcelableListSlice<PackageInfo> getInstalledPackagesFromAllUsers(int flags, boolean filterNoProcess)
            throws RemoteException {
        return vector.getInstalledPackagesFromAllUsers(flags, filterNoProcess);
    }

    /**
     * Vector has no single-package lookup. The third argument is the user id (the LSPosed daemon
     * indexed its per-user result by it), so it is answered from the all-users listing.
     */
    @Override
    public PackageInfo getPackageInfo(String packageName, int flags, int userId) throws RemoteException {
        ParcelableListSlice<PackageInfo> slice = vector.getInstalledPackagesFromAllUsers(flags, false);
        if (slice == null) return null;
        for (PackageInfo info : slice.getList()) {
            if (info == null || info.applicationInfo == null) continue;
            if (packageName.equals(info.packageName) && info.applicationInfo.uid / PER_USER_RANGE == userId) {
                return info;
            }
        }
        return null;
    }

    @Override
    public ParcelableListSlice<ResolveInfo> queryIntentActivitiesAsUser(Intent intent, int flags, int userId)
            throws RemoteException {
        return vector.queryIntentActivitiesAsUser(intent, flags, userId);
    }

    @Override
    public List<UserInfo> getUsers() throws RemoteException {
        List<DeviceUser> users = vector.getUsers();
        List<UserInfo> out = new ArrayList<>(users == null ? 0 : users.size());
        if (users != null) {
            for (DeviceUser u : users) {
                UserInfo info = new UserInfo();
                info.id = u.id;
                info.name = u.name;
                out.add(info);
            }
        }
        return out;
    }

    @Override
    public void forceStopPackage(String packageName, int userId) throws RemoteException {
        vector.forceStopPackage(packageName, userId);
    }

    @Override
    public boolean uninstallPackage(String packageName, int userId) throws RemoteException {
        return vector.uninstallPackage(packageName, userId);
    }

    @Override
    public int installExistingPackageAsUser(String packageName, int userId) throws RemoteException {
        return vector.installExistingPackageAsUser(packageName, userId)
                ? INSTALL_SUCCEEDED : INSTALL_FAILED_INTERNAL_ERROR;
    }

    @Override
    public boolean performDexOptMode(String packageName) throws RemoteException {
        return vector.optimizePackage(packageName);
    }

    /**
     * The manager tells the daemon not to switch users through an intent extra, Vector's daemon
     * takes it as a parameter (the extra's meaning is unchanged).
     */
    @Override
    public int startActivityAsUserWithFeature(Intent intent, int userId) throws RemoteException {
        boolean noUserSwitch = intent.getBooleanExtra("lsp_no_switch_to_user", false);
        return vector.startActivityAsUser(intent, userId, noUserSwitch);
    }

    // ---- device actions ----------------------------------------------------------------------

    @Override
    public void reboot() throws RemoteException {
        vector.reboot();
    }

    /** Best effort: the parasitic manager is restarted by launching the intent again. */
    @Override
    public void restartFor(Intent intent) throws RemoteException {
        try {
            vector.startActivityAsUser(intent, android.os.Process.myUserHandle().hashCode(), true);
        } catch (RuntimeException e) {
            Log.w(TAG, "restartFor failed", e);
        }
    }

    /**
     * Installs a framework zip through the daemon and mirrors its progress lines into the pipe the
     * manager shows in its flash dialog.
     */
    @Override
    public void flashZip(String zipPath, ParcelFileDescriptor outputStream) throws RemoteException {
        final FileOutputStream out = new ParcelFileDescriptor.AutoCloseOutputStream(outputStream);
        vector.installFrameworkZip(zipPath, new IFrameworkInstallReceiver.Stub() {
            @Override
            public void onLine(String line) {
                try {
                    out.write((line + "\n").getBytes());
                    out.flush();
                } catch (IOException e) {
                    Log.w(TAG, "flash output closed", e);
                }
            }

            @Override
            public void onFinished(int exitCode) {
                try {
                    out.close();
                } catch (IOException ignored) {
                }
            }
        });
    }

    // ---- settings ----------------------------------------------------------------------------

    @Override
    public boolean enableStatusNotification() throws RemoteException {
        return vector.isStatusNotificationEnabled();
    }

    @Override
    public void setEnableStatusNotification(boolean enable) throws RemoteException {
        vector.setStatusNotificationEnabled(enable);
    }

    // ---- no counterpart in Vector's daemon -----------------------------------------------------

    /** Vector always obfuscates its framework DEX; the LSPosed switch has nothing to toggle. */
    @Override
    public boolean getDexObfuscate() {
        return true;
    }

    @Override
    public void setDexObfuscate(boolean enable) {
        Log.i(TAG, "setDexObfuscate(" + enable + ") ignored: Vector always obfuscates");
    }

    /** Magisk's DenyList is not visible to Vector's daemon. */
    @Override
    public List<String> getDenyListPackages() {
        return Collections.emptyList();
    }

    @Override
    public void setHiddenIcon(boolean hide) {
        Log.i(TAG, "setHiddenIcon(" + hide + ") ignored: not supported by Vector's daemon");
    }

    @Override
    public void clearApplicationProfileData(String packageName) {
        Log.i(TAG, "clearApplicationProfileData(" + packageName + ") ignored: not supported by Vector's daemon");
    }
}
