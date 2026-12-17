$ErrorActionPreference = 'Stop'
$src = 'C:\Users\ramir\Documentos\GitHub\micras_physical\micras.png'
$dst = 'C:\Users\ramir\Documentos\GitHub\micras_physical\micras-clean.png'

$code = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Collections.Generic;

public static class InkCleaner {
    static int W, H, stride;
    static byte[] buf;

    public static void Clean(string srcPath, string dstPath) {
        using (var bmp0 = new Bitmap(srcPath)) {
            var src = new Bitmap(bmp0.Width, bmp0.Height, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(src)) g.DrawImage(bmp0, 0, 0, src.Width, src.Height);
            W = src.Width; H = src.Height;
            var rect = new Rectangle(0, 0, W, H);
            var bd = src.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            stride = bd.Stride;
            int bytes = stride * H;
            buf = new byte[bytes];
            Marshal.Copy(bd.Scan0, buf, 0, bytes);
            src.UnlockBits(bd);

            // masks are one byte per PIXEL (not per channel)
            byte[] orange = new byte[W * H];
            byte[] core = new byte[W * H]; // final ink to remove (before 1px dilation)

            for (int y = 0; y < H; y++) {
                int ro = y * stride;
                for (int x = 0; x < W; x++) {
                    int p = ro + x * 4;
                    int B = buf[p], G = buf[p + 1], R = buf[p + 2], A = buf[p + 3];
                    int i = y * W + x;
                    bool isNavy = A > 200 && B >= 90 && R <= 78 && G <= 140 && (B - R) >= 55 && (B - G) >= 20 && B <= 251;
                    bool isBlack = A > 200 && R <= 88 && G <= 88 && B <= 88;
                    bool isRed = A > 200 && R >= 190 && G <= 110 && B <= 110 && (R - G) >= 80 && (R - B) >= 80;
                    bool isOrange = A > 200 && R >= 200 && G >= 120 && G <= 235 && B <= 130 && (R - B) >= 70 && (R - G) >= 12;
                    if (isNavy || isBlack || isRed) core[i] = 1;
                    if (isOrange) orange[i] = 1;
                }
            }

            // ---- orange: keep only label-sized clusters (terrain fills are huge) ----
            int OR = 13;
            byte[] odil = DilateMask(orange, OR);
            // components of odil; collect orange pixel indices per comp
            byte[] seen = new byte[W * H];
            int[] stack = new int[W * H];
            List<int>[] compPix = new List<int>[20000];
            int ncomp = 0;
            int[] cMinX = new int[20000], cMaxX = new int[20000], cMinY = new int[20000], cMaxY = new int[20000];
            int[] cCnt = new int[20000];
            for (int i = 0; i < W * H; i++) {
                if (odil[i] == 0 || seen[i] != 0) continue;
                int sp = 0; stack[sp++] = i; seen[i] = 1;
                int minx = W, maxx = 0, miny = H, maxy = 0, oc = 0;
                var list = new List<int>();
                while (sp > 0) {
                    int j = stack[--sp];
                    int x = j % W, y = j / W;
                    if (x < minx) minx = x; if (x > maxx) maxx = x;
                    if (y < miny) miny = y; if (y > maxy) maxy = y;
                    if (orange[j] != 0) { oc++; list.Add(j); }
                    for (int dy = -1; dy <= 1; dy++) {
                        int yy = y + dy; if (yy < 0 || yy >= H) continue;
                        int row = yy * W;
                        for (int dx = -1; dx <= 1; dx++) {
                            if (dx == 0 && dy == 0) continue;
                            int xx = x + dx; if (xx < 0 || xx >= W) continue;
                            int ni = row + xx;
                            if (odil[ni] != 0 && seen[ni] == 0) { seen[ni] = 1; stack[sp++] = ni; }
                        }
                    }
                }
                if (ncomp < 20000) {
                    cMinX[ncomp] = minx; cMaxX[ncomp] = maxx; cMinY[ncomp] = miny; cMaxY[ncomp] = maxy; cCnt[ncomp] = oc;
                    compPix[ncomp] = list; ncomp++;
                }
            }
            for (int c = 0; c < ncomp; c++) {
                int w = cMaxX[c] - cMinX[c] + 1, h = cMaxY[c] - cMinY[c] + 1;
                bool label = cCnt[c] >= 30 && cCnt[c] <= 50000 && w <= 900 && h <= 240;
                if (label) {
                    foreach (int j in compPix[c]) core[j] = 1;
                }
            }

            // ---- remove only classified ink pixels; leave the rest of the base untouched ----
            byte[] fill = core;
            byte[] done = new byte[W * H];
            int[] queue = new int[W * H];
            int qh = 0, qt = 0;
            // push boundary sources (non-fill pixels adjacent to fill)
            for (int y = 0; y < H; y++) {
                for (int x = 0; x < W; x++) {
                    int i = y * W + x;
                    if (fill[i] != 0) continue;
                    bool adj = false;
                    for (int dy = -1; dy <= 1 && !adj; dy++) {
                        int yy = y + dy; if (yy < 0 || yy >= H) continue;
                        for (int dx = -1; dx <= 1; dx++) {
                            if (dx == 0 && dy == 0) continue;
                            int xx = x + dx; if (xx < 0 || xx >= W) continue;
                            if (fill[yy * W + xx] != 0) { adj = true; break; }
                        }
                    }
                    if (adj) queue[qt++] = i;
                }
            }
            int[] dxs = { -1, 0, 1, -1, 1, -1, 0, 1 };
            int[] dys = { -1, -1, -1, 0, 0, 1, 1, 1 };
            while (qh < qt) {
                int i = queue[qh++];
                int p = (i / W) * stride + (i % W) * 4;
                int B = buf[p], G = buf[p + 1], R = buf[p + 2];
                int x = i % W, y = i / W;
                for (int k = 0; k < 8; k++) {
                    int xx = x + dxs[k], yy = y + dys[k];
                    if (xx < 0 || xx >= W || yy < 0 || yy >= H) continue;
                    int j = yy * W + xx;
                    if (fill[j] == 0 || done[j] != 0) continue;
                    done[j] = 1;
                    int q = (j / W) * stride + (j % W) * 4;
                    buf[q] = (byte)B; buf[q + 1] = (byte)G; buf[q + 2] = (byte)R; buf[q + 3] = 255;
                    queue[qt++] = j;
                }
            }

            using (var dst = new Bitmap(W, H, PixelFormat.Format32bppArgb)) {
                var bd2 = dst.LockBits(new Rectangle(0, 0, W, H), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
                Marshal.Copy(buf, 0, bd2.Scan0, buf.Length);
                dst.UnlockBits(bd2);
                dst.Save(dstPath, ImageFormat.Png);
            }
        }
    }

    static byte[] DilateMask(byte[] m, int rad) {
        byte[] tmp = new byte[m.Length];
        byte[] dil = new byte[m.Length];
        int[] diff = new int[Math.Max(W, H) + 2];
        // horizontal expand (per pixel mask m is 1 byte/pixel)
        for (int y = 0; y < H; y++) {
            Array.Clear(diff, 0, diff.Length);
            int off = y * W;
            for (int x = 0; x < W; x++) if (m[off + x] != 0) { int a = x - rad; if (a < 0) a = 0; int b = x + rad + 1; if (b > W) b = W; diff[a]++; diff[b]--; }
            int v = 0; int toff = y * W;
            for (int x = 0; x < W; x++) { v += diff[x]; tmp[toff + x] = (byte)(v > 0 ? 1 : 0); }
        }
        for (int x = 0; x < W; x++) {
            Array.Clear(diff, 0, diff.Length);
            for (int y = 0; y < H; y++) if (tmp[y * W + x] != 0) { int a = y - rad; if (a < 0) a = 0; int b = y + rad + 1; if (b > H) b = H; diff[a]++; diff[b]--; }
            int v = 0;
            for (int y = 0; y < H; y++) { v += diff[y]; dil[y * W + x] = (byte)(v > 0 ? 1 : 0); }
        }
        return dil;
    }
}
'@

Add-Type -TypeDefinition $code -ReferencedAssemblies System.Drawing
[InkCleaner]::Clean($src, $dst)
Write-Output "cleaned -> $dst"
