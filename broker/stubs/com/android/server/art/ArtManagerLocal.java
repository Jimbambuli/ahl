package com.android.server.art;

import com.android.server.art.model.DexoptParams;
import com.android.server.art.model.DexoptResult;
import com.android.server.pm.PackageManagerLocal;

/** Compile-only: the part of ART Service's API for the system server (service-art.jar, the ART module's) that ahl.AppCode uses. */
public final class ArtManagerLocal {
    public DexoptResult dexoptPackage(PackageManagerLocal.FilteredSnapshot snapshot, String packageName, DexoptParams params, android.os.CancellationSignal cancellationSignal) { throw new UnsupportedOperationException(); }
    public long cleanup(PackageManagerLocal.FilteredSnapshot snapshot) { throw new UnsupportedOperationException(); }
}
