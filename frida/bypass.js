// ===========================================================================
// panAPPticon -- generic Frida bypass + observation script
//
// Reusable instrumentation for analysing an Android app on the lab emulator:
//   * root / emulator detection bypasses
//   * TLS certificate-pinning bypass (Conscrypt TrustManagerImpl)
//   * debugger-detection bypass
//   * the app's own android.util.Log output, surfaced on the Frida console
//   * an optional method tracer, scoped to package prefixes you choose
//
// Nothing here is tied to a specific application. Point the tracer at your
// target by editing TRACE_INCLUDE below (e.g. ["com.example."]).
//
// Usage (from the repo root):
//   make frida-run                 # launches FRIDA_SCRIPT against the target
//   make frida-log                 # same, teeing output to a log file
// or directly inside the toolbox:
//   frida -U -f <package> -l /workspace/frida/bypass.js
// ===========================================================================

// ---- Configuration --------------------------------------------------------
var VERBOSE = false;                 // chatty per-call bypass logs
var TRACE   = false;                 // enable the method tracer below
var TRACE_INCLUDE = [];              // class-name prefixes to trace, e.g. ["com.example."]
var TRACE_EXCLUDE = [".ui.", ".view", ".widget", "databinding", "BuildConfig", "R$", "$$"];
var TRACE_SKIP_METHODS = { "toString": 1, "hashCode": 1, "equals": 1 };

// ---- Logging helpers ------------------------------------------------------
var LOG = {
    CORE: "CORE", THREAD: "THREAD", VM: "VM", ROOT: "ROOT",
    SSL: "SSL", DEBUG: "DEBUG", APP: "APP", TRACE: "TRACE", ERROR: "ERROR"
};

function log(tag, msg)  { console.log("[" + tag + "] " + msg); }
function vlog(tag, msg) { if (VERBOSE) log(tag, msg); }
function error(tag, err){ console.error("[ERROR][" + tag + "] " + err); }

// ===========================================================================
// Keep custom threads alive through uncaught exceptions so tracing continues.
// ===========================================================================
Java.perform(function () {
    try {
        var Thread = Java.use("java.lang.Thread");
        var originalDispatch = Thread.dispatchUncaughtException;
        Thread.dispatchUncaughtException.implementation = function (e) {
            var exName = "";
            try { exName = "" + e.$className; } catch (ig) {}
            if (exName.indexOf("ArithmeticException") !== -1) {
                log(LOG.THREAD, "Suppressed ArithmeticException crash: " + e.getMessage());
                return; // keep the thread alive
            }
            return originalDispatch.call(this, e);
        };
    } catch (err) {
        error(LOG.THREAD, "Thread exception hook failed: " + err);
    }
});

// ===========================================================================
// Anti-VM / anti-root / anti-debug / TLS-pinning bypasses.
// ===========================================================================
Java.perform(function () {
    log(LOG.APP, "Initializing bypass script...");

    // --- Spoof Build properties (anti-emulator checks) ---
    try {
        var Build = Java.use("android.os.Build");
        Build.FINGERPRINT.value   = "google/blueline/blueline:10/QP1A.191005.007.A3/5972272:user/release-keys";
        Build.MODEL.value         = "Pixel 3";
        Build.MANUFACTURER.value  = "Google";
        Build.PRODUCT.value       = "blueline";
        Build.DEVICE.value        = "blueline";
        Build.HARDWARE.value      = "qcom";
        Build.BRAND.value         = "google";
        Build.TAGS.value          = "release-keys";
        Build.TYPE.value          = "user";
        try { Build.SERIAL.value  = "123456789ABCDEF"; } catch (e) {}
    } catch (e) {
        error(LOG.VM, "Build spoof failed: " + e);
    }

    // --- System properties (ro.kernel.qemu, ro.secure, ...) ---
    try {
        var SystemProperties = Java.use("android.os.SystemProperties");
        SystemProperties.get.overload('java.lang.String').implementation = function (key) {
            if (key === "ro.kernel.qemu" || key === "ro.hardware.qemu") {
                vlog(LOG.VM, "SystemProperties.get " + key + " -> 0");
                return "0";
            }
            if (key === "ro.secure" || key === "ro.debuggable") return "0";
            if (key === "ro.build.tags") return "release-keys";
            return this.get(key);
        };
    } catch (e) {
        error(LOG.VM, "SystemProperties hook failed: " + e);
    }

    // --- File.exists: hide root / emulator artifacts ---
    try {
        var File = Java.use("java.io.File");
        var dangerousPaths = [
            "/su", "/system/bin/su", "/system/xbin/su", "/sbin/su",
            "/data/local/xbin/su", "/data/local/bin/su", "/system/sd/xbin/su",
            "/system/bin/failsafe/su", "/data/local/su", "/su/bin/su",
            "/system/app/Superuser.apk", "/system/etc/init.d/99SuperSUDaemon",
            "/dev/com.koushikdutta.superuser.daemon/", "/system/xbin/daemonsu",
            "/vendor/bin/su", "/cache/su", "/data/su",
            "goldfish", "qemu", "geny", "nox", "bluestacks"
        ];
        File.exists.implementation = function () {
            var path = this.getAbsolutePath();
            for (var i = 0; i < dangerousPaths.length; i++) {
                if (path.indexOf(dangerousPaths[i]) !== -1) {
                    vlog(LOG.ROOT, "File.exists(" + path + ") -> false");
                    return false;
                }
            }
            return this.exists();
        };
    } catch (e) {
        error(LOG.ROOT, "File.exists hook failed: " + e);
    }

    // --- Runtime.exec / ProcessBuilder: block su / which probes ---
    try {
        var Runtime = Java.use("java.lang.Runtime");
        var ProcessBuilder = Java.use("java.lang.ProcessBuilder");
        var Process = Java.use("java.lang.Process");

        function createFakeProcess() {
            var ByteArrayInputStream  = Java.use("java.io.ByteArrayInputStream");
            var ByteArrayOutputStream = Java.use("java.io.ByteArrayOutputStream");
            var p = Process.$new();
            p.getInputStream.implementation  = function () { return ByteArrayInputStream.$new([]); };
            p.getOutputStream.implementation = function () { return ByteArrayOutputStream.$new(); };
            p.getErrorStream.implementation  = function () { return ByteArrayInputStream.$new([]); };
            p.waitFor.implementation         = function () { return 0; };
            p.exitValue.implementation       = function () { return 0; };
            p.destroy.implementation         = function () {};
            return p;
        }
        function isBlocked(cmd) {
            return cmd.indexOf("su") !== -1 || cmd.indexOf("which") !== -1;
        }

        Runtime.exec.overload('java.lang.String').implementation = function (cmd) {
            if (isBlocked(cmd)) { log(LOG.ROOT, "Runtime.exec blocked: " + cmd); return createFakeProcess(); }
            return this.exec(cmd);
        };
        Runtime.exec.overload('[Ljava.lang.String;').implementation = function (cmds) {
            if (isBlocked(cmds.join(" "))) { log(LOG.ROOT, "Runtime.exec[] blocked"); return createFakeProcess(); }
            return this.exec(cmds);
        };
        Runtime.exec.overload('java.lang.String', '[Ljava.lang.String;').implementation = function (cmd, env) {
            if (isBlocked(cmd)) { log(LOG.ROOT, "Runtime.exec(env) blocked: " + cmd); return createFakeProcess(); }
            return this.exec(cmd, env);
        };
        Runtime.exec.overload('[Ljava.lang.String;', '[Ljava.lang.String;').implementation = function (cmds, env) {
            if (isBlocked(cmds.join(" "))) { log(LOG.ROOT, "Runtime.exec[](env) blocked"); return createFakeProcess(); }
            return this.exec(cmds, env);
        };
        ProcessBuilder.start.implementation = function () {
            if (this.command().toString().indexOf("su") !== -1) {
                log(LOG.ROOT, "ProcessBuilder.start blocked");
                return createFakeProcess();
            }
            return this.start();
        };
    } catch (e) {
        error(LOG.ROOT, "Runtime/ProcessBuilder hook failed: " + e);
    }

    // --- PackageManager: hide known root-management packages ---
    try {
        var PackageManager = Java.use("android.app.ApplicationPackageManager");
        var dangerousPackages = [
            "com.koushikdutta.superuser", "com.thirdparty.superuser",
            "eu.chainfire.supersu", "com.noshufou.android.su",
            "com.zachspong.temprootremovejb", "com.ramdroid.appquarantine",
            "com.koushikdutta.rommanager", "com.koushikdutta.rommanager.license",
            "com.dimonvideo.luckypatcher", "com.chelpus.lackypatch",
            "com.ramdroid.appquarantinepro"
        ];
        PackageManager.getPackageInfo.overload('java.lang.String', 'int').implementation = function (pkg, flags) {
            if (dangerousPackages.indexOf(pkg) !== -1) {
                log(LOG.ROOT, "Package hidden: " + pkg);
                var NameNotFoundException = Java.use("android.content.pm.PackageManager$NameNotFoundException");
                throw NameNotFoundException.$new(pkg);
            }
            return this.getPackageInfo(pkg, flags);
        };
    } catch (e) {
        error(LOG.ROOT, "PackageManager hook failed: " + e);
    }

    // --- UnixFileSystem.checkAccess: deny root paths ---
    try {
        var UnixFileSystem = Java.use("java.io.UnixFileSystem");
        var denyPaths = [
            "/su", "/system/bin/su", "/system/xbin/su", "/sbin/su",
            "/data/local/xbin/su", "/data/local/bin/su", "/system/sd/xbin/su",
            "/system/bin/failsafe/su", "/data/local/su", "/su/bin/su",
            "/system/app/Superuser.apk", "/vendor/bin/su", "/cache/su", "/data/su"
        ];
        UnixFileSystem.checkAccess.implementation = function (file, access) {
            var path = file.toString();
            for (var i = 0; i < denyPaths.length; i++) {
                if (path.indexOf(denyPaths[i]) !== -1) {
                    vlog(LOG.ROOT, "checkAccess denied: " + path);
                    return false;
                }
            }
            return this.checkAccess(file, access);
        };
    } catch (e) {
        error(LOG.ROOT, "UnixFileSystem hook failed: " + e);
    }

    // --- TLS certificate-pinning bypass (Conscrypt) ---
    try {
        var TrustManagerImpl = Java.use('com.android.org.conscrypt.TrustManagerImpl');
        TrustManagerImpl.verifyChain.implementation = function (untrustedChain, trustAnchorChain, host, clientAuth, ocspData, tlsSctData) {
            log(LOG.SSL, "TrustManagerImpl.verifyChain bypassed (" + host + ")");
            return untrustedChain;
        };
        TrustManagerImpl.checkTrustedRecursive.implementation = function (certs, host, clientAuth, untrustedChain, trustAnchorChain, used) {
            log(LOG.SSL, "TrustManagerImpl.checkTrustedRecursive bypassed (" + host + ")");
            return Java.use('java.util.ArrayList').$new();
        };
    } catch (e) {
        error(LOG.SSL, "TrustManagerImpl hook failed: " + e);
    }

    // --- Spoof telephony identifiers (some emulator checks look here) ---
    try {
        var TelephonyManager = Java.use('android.telephony.TelephonyManager');
        TelephonyManager.getNetworkOperatorName.implementation = function () { return "T-Mobile"; };
        TelephonyManager.getSimOperatorName.implementation     = function () { return "T-Mobile"; };
        TelephonyManager.getLine1Number.implementation         = function () { return "+1234567890"; };
    } catch (e) {
        error(LOG.VM, "TelephonyManager hook failed: " + e);
    }

    // --- Debugger-detection bypass ---
    try {
        var Debug = Java.use('android.os.Debug');
        Debug.isDebuggerConnected.implementation = function () { return false; };
        Debug.waitingForDebugger.implementation  = function () { return false; };
    } catch (e) {
        error(LOG.DEBUG, "Debug hook failed: " + e);
    }

    log(LOG.APP, "All bypasses loaded.");
});

// ===========================================================================
// Surface the app's own android.util.Log output on the Frida console.
// ===========================================================================
Java.perform(function () {
    try {
        var Log = Java.use("android.util.Log");
        var levels = ["v", "d", "i", "w", "e", "wtf"];

        levels.forEach(function (lvl) {
            var L = lvl.toUpperCase();
            try {
                Log[lvl].overload("java.lang.String", "java.lang.String").implementation = function (tag, msg) {
                    console.log("[APP-LOG/" + L + "] " + tag + ": " + msg);
                    return this[lvl](tag, msg);
                };
            } catch (e) {}
            try {
                Log[lvl].overload("java.lang.String", "java.lang.String", "java.lang.Throwable").implementation = function (tag, msg, tr) {
                    console.log("[APP-LOG/" + L + "] " + tag + ": " + msg + "  |EX| " + tr);
                    return this[lvl](tag, msg, tr);
                };
            } catch (e) {}
        });

        try {
            Log.w.overload("java.lang.String", "java.lang.Throwable").implementation = function (tag, tr) {
                console.log("[APP-LOG/W] " + tag + ": " + tr);
                return this.w(tag, tr);
            };
        } catch (e) {}

        try {
            Log.println.overload("int", "java.lang.String", "java.lang.String").implementation = function (prio, tag, msg) {
                console.log("[APP-LOG/" + prio + "] " + tag + ": " + msg);
                return this.println(prio, tag, msg);
            };
        } catch (e) {}

        log(LOG.APP, "android.util.Log hooks installed.");
    } catch (e) {
        error(LOG.APP, "Failed to hook Log: " + e);
    }
});

// ===========================================================================
// Optional method tracer -- surface the app's own function calls.
// Set TRACE = true and TRACE_INCLUDE = ["<your.package.>"] at the top.
// ===========================================================================
var _tracedClasses = {};

function _traceMethod(clazz, className, methodName) {
    var overloads;
    try { overloads = clazz[methodName].overloads; } catch (e) { return; }
    overloads.forEach(function (ov) {
        try {
            ov.implementation = function () {
                var a = [];
                for (var i = 0; i < arguments.length; i++) {
                    try { a.push(arguments[i] === null ? "null" : ("" + arguments[i])); }
                    catch (e) { a.push("<?>"); }
                }
                console.log("[TRACE] " + className + "." + methodName + "(" + a.join(", ") + ")");
                var ret = this[methodName].apply(this, arguments);
                if (ret !== undefined && ret !== null) console.log("[TRACE]   " + className + "." + methodName + " = " + ret);
                return ret;
            };
        } catch (e) {}
    });
}

function _traceClass(className) {
    if (_tracedClasses[className]) return;
    _tracedClasses[className] = true;
    var clazz;
    try { clazz = Java.use(className); } catch (e) { return; }
    var methods;
    try { methods = clazz.class.getDeclaredMethods(); } catch (e) { return; }
    var done = {};
    methods.forEach(function (m) {
        var mn = m.getName();
        if (done[mn] || TRACE_SKIP_METHODS[mn] || mn.indexOf("access$") === 0) return;
        done[mn] = true;
        _traceMethod(clazz, className, mn);
    });
    log(LOG.TRACE, "hooked class " + className);
}

function _scanAndTrace() {
    if (!TRACE || TRACE_INCLUDE.length === 0) return;
    Java.enumerateLoadedClasses({
        onMatch: function (name) {
            var k, inc = false;
            for (k = 0; k < TRACE_INCLUDE.length; k++) { if (name.indexOf(TRACE_INCLUDE[k]) === 0) { inc = true; break; } }
            if (!inc) return;
            for (k = 0; k < TRACE_EXCLUDE.length; k++) { if (name.indexOf(TRACE_EXCLUDE[k]) !== -1) return; }
            _traceClass(name);
        },
        onComplete: function () {}
    });
}

if (TRACE) {
    Java.perform(function () {
        if (TRACE_INCLUDE.length === 0) {
            log(LOG.TRACE, "TRACE enabled but TRACE_INCLUDE is empty; set it to your package prefix.");
            return;
        }
        log(LOG.TRACE, "scanning app classes...");
        _scanAndTrace();
        setTimeout(_scanAndTrace, 5000);   // catch classes loaded after startup
        setTimeout(_scanAndTrace, 15000);
    });
}
