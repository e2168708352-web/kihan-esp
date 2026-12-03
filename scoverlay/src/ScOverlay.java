package com.esp;

import android.view.Surface;
import java.lang.reflect.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

/**
 * ScOverlay v2 — 纯 SurfaceControl 悬浮窗（修复版）
 *
 * 相对 v1 修掉的 bug：
 *   B1  删除从未使用的错误 call() 方法
 *   B2  屏幕尺寸不再硬编码，从 SurfaceControl 或 /sys 读，失败才用 1272x2772
 *   B3  drawColor 显式用 CLEAR 模式，否则上一帧残影不消失
 *   B4  lockCanvas 失败时不再让 Surface 锁死（try/finally + 计数保护）
 *   B5  主循环限速，避免 UDP 洪包 100% CPU
 *   B6  UDP 包解析加长度保护，畸形包不崩
 *   B7  layer 每 300 帧校验一次存活，失效自动重建
 */
public class ScOverlay {
    /** 与 espd.conf 的 port= 保持一致；启动时从 conf 覆盖（见 readPortFromConf） */
    static final int DEFAULT_PORT = 29000;
    static int PORT = DEFAULT_PORT;
    static final int MAX_TARGETS = 32;
    static final long MIN_FRAME_MS = 8;   // 最多 125fps，防 CPU 打满
    static final long CLEAR_INTERVAL_MS = 500;  // 「本帧没有 A 行」时主动清屏的节流

    static Class<?> SCls, TCls;
    static Object sc, tx;
    static Method mSetLayer, mSetPos, mSetTrusted, mShow, mApply, mHide;
    static Surface surf;
    static int W = 0, H = 0;

    // 画笔只建一次：每帧 new Paint/PorterDuffXfermode 会在 30fps 下产生
    // 每秒近百个短命对象，长期挂机把 GC 压力堆在游戏同进程组里。
    static android.graphics.Paint pClear, pLine, pDot;

    static void p(String s) { System.out.println("[ScOverlay] " + s); }

    /** 生成一个看起来像系统表面的图层名（随机 hex，每次启动都不同） */
    static String randomLayerName() {
        try {
            java.util.Random r = new java.util.Random();
            // 模仿 SurfaceFlinger 内部 token 风格：小写字母+数字，8~12 位
            String chars = "abcdef0123456789";
            StringBuilder sb = new StringBuilder("SurfaceView[");
            for (int i = 0; i < 10; i++) sb.append(chars.charAt(r.nextInt(chars.length())));
            sb.append(']');
            return sb.toString();
        } catch (Throwable t) {
            return "SurfaceView[f0e1d2c3b4]";
        }
    }

    static Method meth(Class<?> c, String n, Class<?>... sig) throws Exception {
        Method m = c.getDeclaredMethod(n, sig);
        m.setAccessible(true);
        return m;
    }

    /** espd.conf 位置：启动参数 -Dsco.conf 指定，默认与 espd 共用同一份 */
    static String confPath() {
        String path = System.getProperty("sco.conf");
        if (path == null || path.isEmpty()) path = "/data/local/tmp/.esp/espd.conf";
        return path;
    }

    /**
     * 从 espd.conf 读 port（读不到就保持默认 29000）。
     * daemon 侧的端口同样来自这份 conf，两处硬编码分叉会让「改了端口画不出线」
     * 变成一个只能靠抓包才能定位的故障。
     */
    static int readPortFromConf() {
        try {
            java.io.File f = new java.io.File(confPath());
            if (!f.canRead()) return 0;
            try (java.io.BufferedReader br = new java.io.BufferedReader(
                    new java.io.InputStreamReader(new java.io.FileInputStream(f), StandardCharsets.UTF_8))) {
                String line;
                while ((line = br.readLine()) != null) {
                    line = line.trim();
                    if (line.startsWith("port=")) {
                        int v = parseSafe(line.substring(5));
                        if (v > 0 && v <= 65535) return v;
                    }
                }
            }
        } catch (Throwable t) { /* 用默认端口 */ }
        return 0;
    }

    /**
     * 从 espd.conf 读 screen_w / screen_h（0 或读不到时返回 false）。
     * 配置优先于自动探测：多分辨率机型切换后 wm size 可能滞后，
     * 校准过的手工值更可靠。
     */
    static boolean readSizeFromConf() {
        String path = confPath();
        try {
            java.io.File f = new java.io.File(path);
            if (!f.canRead()) return false;
            int cw = 0, ch = 0;
            try (java.io.BufferedReader br = new java.io.BufferedReader(
                    new java.io.InputStreamReader(new java.io.FileInputStream(f), StandardCharsets.UTF_8))) {
                String line;
                while ((line = br.readLine()) != null) {
                    line = line.trim();
                    if (line.startsWith("screen_w=")) cw = parseSafe(line.substring(9));
                    else if (line.startsWith("screen_h=")) ch = parseSafe(line.substring(9));
                }
            }
            if (cw > 0 && ch > 0) { W = cw; H = ch; return true; }
        } catch (Throwable t) { /* 落到自动探测 */ }
        return false;
    }

    static int parseSafe(String s) {
        try { return Integer.parseInt(s.trim()); } catch (Exception e) { return 0; }
    }

    /**
     * 读真实屏幕尺寸。Android 17 没有 fb0 了，改用 wm size。
     * 优先级：espd.conf 手工校准值 > wm size > dumpsys display。
     * 本机有多个 display mode（1272x2772 / 1080x2354），用户可能切换，
     * 所以必须运行时读，不能硬编码。
     */
    static boolean readScreenSize() {
        // 方式 0: espd.conf（人工校准过就以此为准）
        if (readSizeFromConf()) {
            p("screen size from conf = " + W + "x" + H);
            return true;
        }

        // 方式 1: wm size（最直接）
        // 输出可能同时有两行：Physical size / Override size。实际显示尺寸是
        // Override 那行（用户改过分辨率时两行不同，取 Physical 会画歪 15%），
        // 所以遍历完再选，不能取第一个匹配就返回。
        try {
            ProcessBuilder pb = new ProcessBuilder("/system/bin/sh", "-c", "wm size");
            pb.redirectErrorStream(true);
            Process pr = pb.start();
            java.io.BufferedReader br = new java.io.BufferedReader(
                    new java.io.InputStreamReader(pr.getInputStream(), StandardCharsets.UTF_8));
            String line;
            int ow = 0, oh = 0, pw = 0, ph = 0;
            java.util.regex.Pattern pat = java.util.regex.Pattern
                    .compile(".*?([0-9]{3,5})\\s*x\\s*([0-9]{3,5}).*");
            while ((line = br.readLine()) != null) {
                java.util.regex.Matcher m = pat.matcher(line);
                if (!m.matches()) continue;
                int w = Integer.parseInt(m.group(1));
                int h = Integer.parseInt(m.group(2));
                if (w <= 0 || h <= 0) continue;
                if (line.contains("Override")) { ow = w; oh = h; }
                else if (line.contains("Physical")) { pw = w; ph = h; }
            }
            br.close(); pr.destroy();
            if (ow > 0 && oh > 0) { W = ow; H = oh; return true; }
            if (pw > 0 && ph > 0) { W = pw; H = ph; return true; }
        } catch (Throwable t) { /* 下一个 */ }

        // 方式 2: dumpsys display 里的 real WxH
        try {
            ProcessBuilder pb = new ProcessBuilder("/system/bin/sh", "-c",
                    "dumpsys display 2>/dev/null | grep -m1 'real '");
            pb.redirectErrorStream(true);
            Process pr = pb.start();
            java.io.BufferedReader br = new java.io.BufferedReader(
                    new java.io.InputStreamReader(pr.getInputStream(), StandardCharsets.UTF_8));
            String line = br.readLine();
            br.close(); pr.destroy();
            if (line != null) {
                java.util.regex.Matcher m = java.util.regex.Pattern
                        .compile(".*?real\\s+([0-9]{3,5})\\s*x\\s*([0-9]{3,5}).*").matcher(line);
                if (m.matches()) {
                    W = Integer.parseInt(m.group(1));
                    H = Integer.parseInt(m.group(2));
                    if (W > 0 && H > 0) return true;
                }
            }
        } catch (Throwable t) { /* 兜底 */ }

        return false;
    }

    static void initLayer() throws Exception {
        Class<?> S = Class.forName("android.view.SurfaceControl");
        Class<?> B = Class.forName("android.view.SurfaceControl$Builder");
        Class<?> T = Class.forName("android.view.SurfaceControl$Transaction");
        SCls = S; TCls = T;

        if (!readScreenSize()) {
            // 兜底：不写死具体机型，用通用竖屏比例并在日志里明确警告
            W = 1080; H = 2400;
            p("⚠ 读不到屏幕尺寸，用通用兜底 " + W + "x" + H
              + "（请检查 espd.conf 的 screen_w/screen_h，或设备 wm size 权限）");
        } else {
            p("screen size = " + W + "x" + H);
        }

        Constructor<?> bc = B.getDeclaredConstructor();
        bc.setAccessible(true);
        Object b = bc.newInstance();
        // 图层名伪装：用随机 hex，避免 esp_overlay 这种可识别名字出现在
        // dumpsys SurfaceFlinger --list 里（shell/app 都能查）
        meth(B, "setName", String.class).invoke(b, randomLayerName());
        meth(B, "setBufferSize", int.class, int.class).invoke(b, W, H);
        meth(B, "setFormat", int.class).invoke(b, 1);   // RGBA_8888
        sc = meth(B, "build").invoke(b);

        // Transaction 方法一次性缓存
        mSetLayer   = meth(T, "setLayer", S, int.class);
        mSetPos     = meth(T, "setPosition", S, float.class, float.class);
        mShow       = meth(T, "show", S);
        mHide       = meth(T, "hide", S);
        mApply      = meth(T, "apply");
        try { mSetTrusted = meth(T, "setTrustedOverlay", S, boolean.class); } catch (Throwable t) { mSetTrusted = null; }

        Constructor<?> tc = T.getDeclaredConstructor(); tc.setAccessible(true);
        tx = tc.newInstance();
        mSetLayer.invoke(tx, sc, Integer.MAX_VALUE);
        if (mSetTrusted != null) mSetTrusted.invoke(tx, sc, true);
        mSetPos.invoke(tx, sc, 0f, 0f);
        mShow.invoke(tx, sc);
        mApply.invoke(tx);

        Constructor<Surface> sc2 = Surface.class.getDeclaredConstructor(S);
        sc2.setAccessible(true);
        surf = sc2.newInstance(sc);
        p("layer ready " + W + "x" + H + " valid=" + surf.isValid());
    }

    /** 重建 layer（Surface 失效时用） */
    static void rebuildLayer() {
        try {
            if (surf != null) { try { surf.release(); } catch (Throwable ignored) {} }
            initLayer();
            p("layer rebuilt");
        } catch (Throwable t) {
            p("rebuild FAILED: " + t);
        }
    }

    // ---- 帧解析 ----
    static class Target { float nx, ny, dist; int hp, mx, cd, oa; }
    static class Self { float nx, ny, spd; int ang, vang; boolean has; }

    static float pf(String s, float d) {
        if (s == null || s.isEmpty()) return d;
        try { return Float.parseFloat(s); } catch (Exception e) { return d; }
    }
    static int pi(String s, int d) {
        if (s == null || s.isEmpty()) return d;
        try { return Integer.parseInt(s); } catch (Exception e) { return d; }
    }

    static void hideLayer() {
        try {
            Constructor<?> tc = TCls.getDeclaredConstructor(); tc.setAccessible(true);
            Object t = tc.newInstance();
            mHide.invoke(t, sc);
            mApply.invoke(t);
        } catch (Throwable ignored) {}
    }

    /** 一次性建好画笔：draw 走 30fps 热路径，每帧 new 会持续产生垃圾对象 */
    static void initPaints() {
        if (pLine != null) return;
        android.graphics.Paint clear = new android.graphics.Paint();
        clear.setXfermode(new android.graphics.PorterDuffXfermode(
                android.graphics.PorterDuff.Mode.CLEAR));
        pClear = clear;

        android.graphics.Paint line = new android.graphics.Paint();
        line.setAntiAlias(true);
        line.setStrokeWidth(6f);
        line.setColor(0xFFFF3030);
        pLine = line;

        android.graphics.Paint dot = new android.graphics.Paint();
        dot.setAntiAlias(true);
        dot.setColor(0xFFFFFFFF);
        pDot = dot;
    }

    /** 只清屏、不画线：用于「这一帧没有任何 A 行」的场合 */
    static void clearFrame() {
        if (surf == null || !surf.isValid()) return;
        if (pClear == null) initPaints();
        android.graphics.Canvas c = null;
        try {
            c = surf.lockCanvas(null);
            if (c == null) return;
            c.drawPaint(pClear);
        } catch (Throwable t) {
        } finally {
            if (c != null) {
                try { surf.unlockCanvasAndPost(c); } catch (Throwable ignored) {}
            }
        }
    }

    static void draw(List<Target> us, Self self) {
        if (surf == null || !surf.isValid()) return;
        if (pLine == null) initPaints();
        android.graphics.Canvas c = null;
        try {
            c = surf.lockCanvas(null);
            if (c == null) return;

            // B3: 用 CLEAR 模式清屏，否则上一帧残影不消失
            c.drawPaint(pClear);

            float sx = self.nx * W, sy = self.ny * H;
            for (Target u : us) {
                if (u.nx < 0f || u.nx > 1f || u.ny < 0f || u.ny > 1f) continue;
                float ex = u.nx * W, ey = u.ny * H;
                c.drawLine(sx, sy, ex, ey, pLine);
                c.drawCircle(ex, ey, 8f, pDot);
            }
        } catch (Throwable t) {
            // 单帧失败不致命
        } finally {
            // B4: 无论画失败还是成功，必须 unlock，否则 Surface 永久锁死
            if (c != null) {
                try { surf.unlockCanvasAndPost(c); } catch (Throwable ignored) {}
            }
        }
    }

    public static void main(String[] args) {
        p("start sdk=" + android.os.Build.VERSION.SDK_INT + " domain=" + readCtx());
        try { initLayer(); initPaints(); } catch (Throwable t) { p("initLayer FATAL: " + t); return; }

        int cp = readPortFromConf();
        if (cp > 0) PORT = cp;

        DatagramSocket sock;
        try {
            sock = new DatagramSocket(null);
            sock.setReuseAddress(true);
            sock.bind(new InetSocketAddress("127.0.0.1", PORT));
            sock.setSoTimeout(5000);   // 5 秒无包就检查 layer 存活
            p("listening 127.0.0.1:" + PORT + (cp > 0 ? " (from conf)" : " (default)"));
        } catch (Throwable t) { p("bind FATAL: " + t); return; }

        byte[] buf = new byte[4096];
        List<Target> targets = new ArrayList<>();
        Self self = new Self();
        boolean inFrame = false;
        int frames = 0, draws = 0;
        long lastDraw = 0;
        long lastClear = 0;
        // 复用同一个包对象：每帧 new DatagramPacket 同样是无谓的垃圾
        DatagramPacket pkt = new DatagramPacket(buf, buf.length);

        while (true) {
            try {
                pkt.setLength(buf.length);
                sock.receive(pkt);

                int len = pkt.getLength();
                if (len <= 0 || len > buf.length) continue;   // B6
                String msg = new String(pkt.getData(), pkt.getOffset(), len, StandardCharsets.UTF_8);

                for (String raw : msg.split("\n")) {
                    String line = raw.trim();
                    if (line.isEmpty()) continue;

                    if (line.equals("FRAME")) {
                        inFrame = true; targets.clear(); self.has = false; continue;
                    }
                    if (line.equals("END")) {
                        if (inFrame) {
                            frames++;
                            long now = System.currentTimeMillis();
                            // 只要收到 A 行就画 —— targets 为空时 draw 只做清屏。
                            // 以前要求 !targets.isEmpty()，敌人消失后上一帧的线会一直挂在屏幕上，
                            // 直到 5s 无包超时才 hideLayer，看起来像「幽灵敌人」。
                            if (self.has && (now - lastDraw) >= MIN_FRAME_MS) {
                                draw(targets, self);
                                lastDraw = now;
                                draws++;
                            } else if (!self.has && (now - lastClear) >= CLEAR_INTERVAL_MS) {
                                // daemon 在跑但这一帧没给出 A 行（未进对局 / 解析失败）。
                                // 注意：只要还收得到包，socket 就不会超时，hideLayer 永不执行，
                                // 所以这里必须主动清屏，否则旧线会永久留在屏幕上。
                                clearFrame();
                                lastClear = now;
                            }
                            if (frames % 300 == 0) {
                                p("frames=" + frames + " draws=" + draws);
                                // B7: 校验 layer
                                if (surf == null || !surf.isValid()) rebuildLayer();
                            }
                            // 前 10 帧立即打印，方便验证链路
                            if (frames <= 10) {
                                p("frame#" + frames + " targets=" + targets.size()
                                  + " self=" + (self.has ? "yes" : "no") + " -> draw");
                            }
                        }
                        inFrame = false; continue;
                    }
                    if (!inFrame) continue;

                    if (line.startsWith("U ")) {
                        if (targets.size() >= MAX_TARGETS) continue;
                        String[] f = line.split("\\s+");
                        if (f.length >= 8) {
                            Target t = new Target();
                            t.nx = pf(f[1], 0f); t.ny = pf(f[2], 0f);
                            t.hp = pi(f[3], -1); t.mx = pi(f[4], -1);
                            t.cd = pi(f[6], -1); t.dist = pf(f[7], 0f);
                            t.oa = f.length >= 9 ? pi(f[8], -999) : -999;
                            targets.add(t);
                        }
                    } else if (line.startsWith("A ")) {
                        String[] f = line.split("\\s+");
                        if (f.length >= 6) {
                            self.nx = pf(f[1], 0.5f); self.ny = pf(f[2], 0.85f);
                            self.ang = pi(f[3], 0); self.vang = pi(f[4], -999);
                            self.spd = pf(f[5], 0f);
                            self.has = true;
                        }
                    }
                }
            } catch (java.net.SocketTimeoutException ste) {
                // 无帧超时：验证 layer，没目标就隐藏
                if (surf == null || !surf.isValid()) rebuildLayer();
                if (targets.isEmpty()) hideLayer();
            } catch (Throwable t) {
                // 单次错误不致命
            }
        }
    }

    static String readCtx() {
        try {
            byte[] b = java.nio.file.Files.readAllBytes(
                    java.nio.file.Paths.get("/proc/self/attr/current"));
            return new String(b, StandardCharsets.UTF_8).trim();
        } catch (Throwable t) { return "?"; }
    }
}
