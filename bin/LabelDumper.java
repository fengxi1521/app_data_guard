import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.List;

/**
 * 以 root 身份通过 app_process 运行，读取已安装应用的 包名<TAB>应用名。
 * 全部使用反射，避免编译期依赖 android.jar。
 */
public final class LabelDumper {
    public static void main(String[] args) {
        try {
            Class<?> atClass = Class.forName("android.app.ActivityThread");
            Object at = atClass.getMethod("systemMain").invoke(null);
            Object ctx = atClass.getMethod("getSystemContext").invoke(at);
            Class<?> ctxClass = Class.forName("android.content.Context");
            Object pm = ctxClass.getMethod("getPackageManager").invoke(ctx);
            Class<?> pmClass = Class.forName("android.content.pm.PackageManager");
            Class<?> aiClass = Class.forName("android.content.pm.ApplicationInfo");

            @SuppressWarnings("unchecked")
            List<Object> apps = (List<Object>) pmClass
                    .getMethod("getInstalledApplications", int.class)
                    .invoke(pm, 0);
            Method getLabel = pmClass.getMethod("getApplicationLabel", aiClass);
            Field pkgField = aiClass.getField("packageName");

            StringBuilder sb = new StringBuilder(8192);
            for (Object ai : apps) {
                String pkg = (String) pkgField.get(ai);
                if (pkg == null || pkg.isEmpty()) {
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
                sb.append(pkg).append('\t').append(label).append('\n');
            }
            System.out.print(sb);
        } catch (Throwable t) {
            System.err.println("labeldumper failed: " + t);
            System.exit(1);
        }
    }
}
