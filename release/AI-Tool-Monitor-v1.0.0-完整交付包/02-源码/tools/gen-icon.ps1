param([string]$Out = (Join-Path $PSScriptRoot '..\assets\app.ico'))

Add-Type -ReferencedAssemblies System.Drawing @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.IO;

public static class IconGen
{
    public static string Make(string outPath)
    {
        int[] sizes = { 16, 24, 32, 48, 64, 128, 256 };
        byte[][] pngs = new byte[sizes.Length][];
        for (int i = 0; i < sizes.Length; i++)
        {
            using (Bitmap bmp = new Bitmap(sizes[i], sizes[i]))
            {
                using (Graphics g = Graphics.FromImage(bmp))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                    g.Clear(Color.Transparent);

                    float s = sizes[i];
                    float r = s * 0.22f;
                    if (r < 1) r = 1;
                    GraphicsPath p = new GraphicsPath();
                    p.AddArc(0, 0, 2 * r, 2 * r, 180, 90);
                    p.AddArc(s - 2 * r, 0, 2 * r, 2 * r, 270, 90);
                    p.AddArc(s - 2 * r, s - 2 * r, 2 * r, 2 * r, 0, 90);
                    p.AddArc(0, s - 2 * r, 2 * r, 2 * r, 90, 90);
                    p.CloseFigure();
                    using (SolidBrush b = new SolidBrush(Color.FromArgb(255, 22, 27, 34))) g.FillPath(b, p);

                    float pad = s * 0.18f;
                    float pw = Math.Max(1f, s * 0.08f);
                    using (Pen pen = new Pen(Color.FromArgb(255, 62, 207, 142), pw))
                        g.DrawEllipse(pen, pad, pad, s - 2 * pad, s - 2 * pad);

                    float fs = s * (sizes[i] <= 24 ? 0.42f : 0.46f);
                    using (Font f = new Font("Segoe UI", fs, FontStyle.Bold, GraphicsUnit.Pixel))
                    {
                        StringFormat fmt = new StringFormat();
                        fmt.Alignment = StringAlignment.Center;
                        fmt.LineAlignment = StringAlignment.Center;
                        fmt.FormatFlags = StringFormatFlags.NoWrap;
                        using (SolidBrush wb = new SolidBrush(Color.FromArgb(255, 240, 246, 252)))
                            g.DrawString("A", f, wb, new RectangleF(0, sizes[i] <= 24 ? 0f : 1f, s, s), fmt);
                    }
                }
                using (MemoryStream ms = new MemoryStream())
                {
                    bmp.Save(ms, System.Drawing.Imaging.ImageFormat.Png);
                    pngs[i] = ms.ToArray();
                }
            }
        }

        using (FileStream fs = File.Create(outPath))
        using (BinaryWriter bw = new BinaryWriter(fs))
        {
            bw.Write((ushort)0);
            bw.Write((ushort)1);
            bw.Write((ushort)sizes.Length);
            int offset = 6 + 16 * sizes.Length;
            for (int i = 0; i < sizes.Length; i++)
            {
                int w = sizes[i] >= 256 ? 0 : sizes[i];
                bw.Write((byte)w);
                bw.Write((byte)w);
                bw.Write((byte)0);
                bw.Write((byte)0);
                bw.Write((ushort)1);
                bw.Write((ushort)32);
                bw.Write((uint)pngs[i].Length);
                bw.Write((uint)offset);
                offset += pngs[i].Length;
            }
            for (int i = 0; i < sizes.Length; i++) bw.Write(pngs[i]);
        }
        return new FileInfo(outPath).Length + " bytes / " + sizes.Length + " 尺寸";
    }
}
'@

Write-Host ("app.ico: " + [IconGen]::Make((Resolve-Path (Split-Path $Out -Parent)).Path + '\' + (Split-Path $Out -Leaf)))
