import java.io.File;
import java.io.FileOutputStream;
import java.io.PrintStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.List;

/**
 * 以 root 身份通过 app_process 运行：
 * 输出用户应用 包名<TAB>应用名<TAB>是否XP模块，并按需导出 96px 图标到指定目录。
 * 全部使用反射，避免编译期依赖 android.jar。
 *
 * 应用名会逐行输出并立即 flush：即使图标生成耗时被超时中断，
 * 已经拿到的名字也不会丢失。
 *
 * 用法：AppInfoDumper [labels|icons|all] [图标目录]
 */
public final class AppInfoDumper {
    private static final int ICON_SIZE = 96;

    public static void main(String[] args) {
        String mode = args.length > 0 ? args[0] : "all";
        String iconDir = args.length > 1 ? args[1] : "/data/adb/app_data_guard/cache/icons";
        boolean wantLabels = !"icons".equals(mode);
        boolean wantIcons = !"labels".equals(mode);
        int labelCount = 0;
        int iconOk = 0;
        int iconFail = 0;

        try {
            System.err.println("start mode=" + mode + " sdk=" + System.getProperty("ro.build.version.sdk"));

            // ActivityThread 的构造需要当前线程已有 Looper，否则 systemMain 会抛
            // InvocationTargetException（app_process 启动时默认没有 Looper）
            prepareLooper();

            Class<?> atClass = Class.forName("android.app.ActivityThread");
            Object at = systemMain(atClass);
            Object ctx = atClass.getMethod("getSystemContext").invoke(at);
            if (ctx == null) {
                ctx = atClass.getMethod("getInitialApplication").invoke(at);
            }
            Class<?> ctxClass = Class.forName("android.content.Context");
            Object pm = ctxClass.getMethod("getPackageManager").invoke(ctx);
            System.err.println("ctx=" + ctx.getClass().getName() + " pm=" + pm.getClass().getName());

            Class<?> pmClass = Class.forName("android.content.pm.PackageManager");
            Class<?> aiClass = Class.forName("android.content.pm.ApplicationInfo");
            @SuppressWarnings("unchecked")
            List<Object> apps = (List<Object>) pmClass
                    .getMethod("getInstalledApplications", int.class)
                    .invoke(pm, 0);
            System.err.println("apps=" + apps.size());

            Field pkgField = aiClass.getField("packageName");
            Field flagsField = aiClass.getField("flags");

            // 先输出应用名：逐行 flush，图标再慢也不会让名字一起丢失
            if (wantLabels) {
                PrintStream out = System.out;
                Method getLabel = pmClass.getMethod("getApplicationLabel", aiClass);
                Method getAppInfo = pmClass.getMethod("getApplicationInfo", String.class, int.class);
                Field metaField = aiClass.getField("metaData");
                Class<?> bundleClass = Class.forName("android.os.Bundle");
                Method getBool = bundleClass.getMethod("getBoolean", String.class);
                for (Object ai : apps) {
                    String pkg = (String) pkgField.get(ai);
                    if (pkg == null || pkg.isEmpty()) {
                        continue;
                    }
                    int flags = flagsField.getInt(ai);
                    if ((flags & 1) != 0) {
                        continue;
                    }
                    String label;
                    try {
                        label = String.valueOf(getLabel.invoke(pm, ai));
                    } catch (Throwable t) {
                        label = pkg;
                    }
                    if (label == null || label.isEmpty() || "null".equals(label)) {
                        label = pkg;
                    }
                    label = label.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ');

                    // XP / LSPosed 模块：AndroidManifest 里声明 xposedmodule=true
                    int xp = 0;
                    try {
                        Object ai2 = getAppInfo.invoke(pm, pkg, 128); // GET_META_DATA
                        Object md = metaField.get(ai2);
                        if (md != null) {
                            Object v = getBool.invoke(md, "xposedmodule");
                            if (v instanceof Boolean && ((Boolean) v).booleanValue()) {
                                xp = 1;
                            }
                        }
                    } catch (Throwable t) {
                        xp = 0;
                    }

                    out.print(pkg);
                    out.print('\t');
                    out.print(label);
                    out.print('\t');
                    out.println(xp);
                    out.flush();
                    labelCount++;
                }
            }

            if (wantIcons) {
                File dir = new File(iconDir);
                if (!dir.exists() && !dir.mkdirs()) {
                    System.err.println("mkdirs failed: " + iconDir);
                    wantIcons = false;
                }

                if (wantIcons) {
                    Method getIcon = pmClass.getMethod("getApplicationIcon", aiClass);
                    for (Object ai : apps) {
                        String pkg = (String) pkgField.get(ai);
                        if (pkg == null || pkg.isEmpty()) {
                            continue;
                        }
                        int flags = flagsField.getInt(ai);
                        if ((flags & 1) != 0) {
                            continue;
                        }
                        try {
                            if (dumpIcon(pm, getIcon, ai, pkg, dir)) {
                                iconOk++;
                            }
                        } catch (Throwable t) {
                            iconFail++;
                            if (iconFail <= 5) {
                                System.err.println("icon failed: " + pkg + " " + t);
                            }
                        }
                    }
                }
            }

            System.err.println("done labels=" + labelCount + " icons=" + iconOk + " failed=" + iconFail);
        } catch (Throwable t) {
            System.err.println("appinfodumper failed: " + rootCause(t));
            t.printStackTrace(System.err);
            System.exit(1);
        }
    }

    private static void prepareLooper() {
        try {
            Class<?> looperClass = Class.forName("android.os.Looper");
            looperClass.getMethod("prepareMainLooper").invoke(null);
            System.err.println("looper prepared");
        } catch (Throwable t) {
            // 已经准备过会抛“Only one Looper may be created per thread”，忽略即可
            System.err.println("prepare looper: " + rootCause(t));
        }
    }

    private static Object systemMain(Class<?> atClass) throws Throwable {
        try {
            Object at = atClass.getMethod("systemMain").invoke(null);
            System.err.println("systemMain ok");
            return at;
        } catch (Throwable t) {
            System.err.println("systemMain failed: " + rootCause(t));
        }

        // 兜底：直接 new ActivityThread() 并调用隐藏的 attach(true, 0)，
        // 绕开 systemMain 里的图形相关初始化
        try {
            Constructor<?> ctor = atClass.getDeclaredConstructor();
            ctor.setAccessible(true);
            Object at = ctor.newInstance();
            Method attach = atClass.getDeclaredMethod("attach", boolean.class, int.class);
            attach.setAccessible(true);
            attach.invoke(at, Boolean.TRUE, Integer.valueOf(0));
            System.err.println("activityThread attach fallback ok");
            return at;
        } catch (Throwable t2) {
            System.err.println("activityThread fallback failed: " + rootCause(t2));
            throw t2;
        }
    }

    private static String rootCause(Throwable t) {
        Throwable c = t;
        int depth = 0;
        while (c.getCause() != null && c.getCause() != c && depth < 10) {
            c = c.getCause();
            depth++;
        }
        return c.getClass().getName() + ": " + c.getMessage();
    }

    private static boolean dumpIcon(Object pm, Method getIcon, Object ai, String pkg, File dir)
            throws Exception {
        File out = new File(dir, pkg + ".png");
        if (out.length() > 0) {
            return true;
        }

        Object icon = getIcon.invoke(pm, ai);
        if (icon == null) {
            return false;
        }

        Class<?> drawableClass = Class.forName("android.graphics.drawable.Drawable");
        Class<?> bitmapClass = Class.forName("android.graphics.Bitmap");
        Class<?> configClass = Class.forName("android.graphics.Bitmap$Config");
        Class<?> canvasClass = Class.forName("android.graphics.Canvas");
        Class<?> formatClass = Class.forName("android.graphics.Bitmap$CompressFormat");

        @SuppressWarnings({"rawtypes", "unchecked"})
        Object config = Enum.valueOf((Class) configClass, "ARGB_8888");
        Object bitmap = bitmapClass
                .getMethod("createBitmap", int.class, int.class, configClass)
                .invoke(null, ICON_SIZE, ICON_SIZE, config);
        Object canvas = canvasClass.getConstructor(bitmapClass).newInstance(bitmap);

        drawableClass.getMethod("setBounds", int.class, int.class, int.class, int.class)
                .invoke(icon, 0, 0, ICON_SIZE, ICON_SIZE);
        drawableClass.getMethod("draw", canvasClass).invoke(icon, canvas);

        @SuppressWarnings({"rawtypes", "unchecked"})
        Object png = Enum.valueOf((Class) formatClass, "PNG");
        FileOutputStream fos = new FileOutputStream(out);
        try {
            bitmapClass.getMethod("compress", formatClass, int.class, java.io.OutputStream.class)
                    .invoke(bitmap, png, 100, fos);
        } finally {
            fos.close();
        }
        if (out.length() == 0) {
            out.delete();
            return false;
        }
        return true;
    }
}
