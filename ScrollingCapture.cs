using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Forms;

sealed class ScrollImage : IDisposable {
    public enum Update { Added, Unchanged, Unmatched, Limit }

    const int Columns = 20;
    const int RowBytes = Columns * 4;
    readonly List<Bitmap> parts = new List<Bitmap>();
    readonly int width, frameHeight;
    byte[] last;
    public int Height { get; private set; }

    public ScrollImage(Bitmap first) {
        parts.Add(first);
        width = first.Width;
        Height = frameHeight = first.Height;
        last = Rows(first);
    }

    static byte[] Rows(Bitmap image) {
        using (Bitmap scaled = new Bitmap(Columns, image.Height, PixelFormat.Format32bppArgb)) {
            using (Graphics graphics = Graphics.FromImage(scaled)) {
                graphics.InterpolationMode = InterpolationMode.HighQualityBilinear;
                graphics.DrawImage(image, new Rectangle(0, 0, Columns, image.Height),
                    new Rectangle(0, 0, image.Width, image.Height), GraphicsUnit.Pixel);
            }
            BitmapData bits = scaled.LockBits(new Rectangle(0, 0, Columns, image.Height),
                ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try {
                byte[] pixels = new byte[RowBytes * image.Height];
                for (int y = 0; y < image.Height; y++)
                    Marshal.Copy(IntPtr.Add(bits.Scan0, y * bits.Stride), pixels, y * RowBytes, RowBytes);
                return pixels;
            } finally {
                scaled.UnlockBits(bits);
            }
        }
    }

    double Score(byte[] next, int shift) {
        int overlap = frameHeight - shift;
        int difference = 0;
        for (int sample = 1; sample <= 12; sample++) {
            int row = sample * overlap / 13 * RowBytes;
            int offset = shift * RowBytes;
            for (int x = 0; x < RowBytes; x++) {
                if ((x & 3) == 3) continue;
                difference += Math.Abs(last[row + offset + x] - next[row + x]);
            }
        }
        return difference / 720.0;
    }

    public Update Append(Bitmap image) {
        if (image.Width != width || image.Height != frameHeight || frameHeight < 24)
            return Update.Unmatched;
        byte[] next = Rows(image);
        double baseline = Score(next, 0);
        if (baseline < 0.25) return Update.Unchanged;
        double[] scores = new double[frameHeight * 3 / 4 + 1];
        int best = 1;
        for (int shift = 1; shift < scores.Length; shift++) {
            scores[shift] = Score(next, shift);
            if (scores[shift] < scores[best]) best = shift;
        }
        if (scores[best] >= Math.Min(7.5, baseline * 0.72)) return Update.Unmatched;
        for (int shift = 1; shift < scores.Length; shift++)
            if (Math.Abs(shift - best) > 3 && scores[shift] <= scores[best] + 0.18) return Update.Unmatched;
        if (Height + best > Math.Min(24000, 42000000 / width) || parts.Count >= 80) return Update.Limit;
        parts.Add(image.Clone(new Rectangle(0, frameHeight - best, width, best), PixelFormat.Format32bppRgb));
        last = next;
        Height += best;
        return Update.Added;
    }

    public Bitmap Build() {
        Bitmap bitmap = new Bitmap(width, Height, PixelFormat.Format32bppArgb);
        using (Graphics graphics = Graphics.FromImage(bitmap)) {
            int top = 0;
            foreach (Bitmap part in parts) {
                graphics.DrawImageUnscaled(part, 0, top);
                top += part.Height;
            }
        }
        return bitmap;
    }

    public void Dispose() {
        foreach (Bitmap part in parts) part.Dispose();
        parts.Clear();
    }
}

sealed class ScrollingCapture : Form {
    readonly Rectangle region;
    readonly Label status = new Label();
    readonly Timer captureTimer = new Timer();
    readonly ScrollImage image;
    Bitmap result;
    TrackBar trim;
    Panel viewport;
    Control preview;
    bool closing;

    public ScrollingCapture(Rectangle region, Bitmap first) {
        this.region = region;
        image = new ScrollImage(first);
        Text = "SnipLite 滚动截图";
        Font = new Font("Microsoft YaHei UI", 9f);
        FormBorderStyle = FormBorderStyle.FixedToolWindow;
        StartPosition = FormStartPosition.Manual;
        ShowInTaskbar = false;
        TopMost = true;
        KeyPreview = true;
        ClientSize = new Size(430, 96);
        status.Text = "向下滚动内容，保留至少四分之一重叠，再采集下一屏。";
        status.Dock = DockStyle.Top;
        status.Height = 46;
        status.Padding = new Padding(10, 9, 10, 0);
        Controls.Add(status);
        Controls.Add(Buttons(Button("采集下一屏", Next), Button("完成并预览", Preview), Button("取消", Close)));
        Rectangle area = Screen.FromRectangle(region).WorkingArea;
        int right = region.Right + 8;
        int left = region.Left - Width - 8;
        int x = right + Width <= area.Right ? right : left >= area.Left ? left : area.Left + (area.Width - Width) / 2;
        Location = new Point(x, area.Top + 8);
        captureTimer.Interval = 180;
        captureTimer.Tick += delegate {
            captureTimer.Stop();
            GetFrame();
        };
        KeyDown += delegate(object sender, KeyEventArgs e) { if (e.KeyCode == Keys.Escape) Close(); };
    }

    static Button Button(string text, Action action) {
        Button button = new Button { Text = text, AutoSize = true, Height = 27, Margin = new Padding(4) };
        button.Click += delegate { action(); };
        return button;
    }

    static FlowLayoutPanel Buttons(params Control[] controls) {
        FlowLayoutPanel bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 42, Padding = new Padding(7, 3, 0, 0) };
        bar.Controls.AddRange(controls);
        return bar;
    }

    void Next() {
        Hide();
        captureTimer.Start();
    }

    void GetFrame() {
        try {
            using (Bitmap frame = new Bitmap(region.Width, region.Height, PixelFormat.Format32bppRgb)) {
                using (Graphics graphics = Graphics.FromImage(frame)) graphics.CopyFromScreen(region.Location, Point.Empty, region.Size);
                switch (image.Append(frame)) {
                    case ScrollImage.Update.Added:
                        status.Text = "已拼接至 " + image.Height + " 像素。可继续滚动或完成预览。";
                        break;
                    case ScrollImage.Update.Unchanged:
                        status.Text = "画面未变化。请先向下滚动，再采集。";
                        break;
                    case ScrollImage.Update.Unmatched:
                        status.Text = "无法确认重叠区域。请向上滚回一些，再小幅向下滚动。";
                        break;
                    case ScrollImage.Update.Limit:
                        status.Text = "已达到长图上限，请完成预览。";
                        break;
                }
            }
        } catch (Exception ex) {
            status.Text = "采集失败：" + ex.Message;
        } finally {
            if (!closing) { Show(); Activate(); }
        }
    }

    int TrimmedHeight { get { return result.Height - trim.Value; } }

    void Preview() {
        try {
            result = image.Build();
        } catch (Exception ex) {
            status.Text = "无法生成长图：" + ex.Message;
            return;
        }
        SuspendLayout();
        while (Controls.Count != 0) Controls[0].Dispose();
        image.Dispose();
        Text = "SnipLite 长截图预览";
        Rectangle area = Screen.FromRectangle(region).WorkingArea;
        ClientSize = new Size(Math.Min(500, area.Width - 30), Math.Min(530, area.Height - 50));
        Location = new Point(area.Left + (area.Width - Width) / 2, area.Top + (area.Height - Height) / 2);
        viewport = new Panel { Dock = DockStyle.Fill, AutoScroll = true, BackColor = Ui.Group };
        preview = new Control();
        preview.Paint += delegate(object sender, PaintEventArgs e) {
            e.Graphics.InterpolationMode = InterpolationMode.HighQualityBilinear;
            e.Graphics.DrawImage(result, preview.ClientRectangle,
                new Rectangle(0, 0, result.Width, TrimmedHeight), GraphicsUnit.Pixel);
        };
        viewport.Controls.Add(preview);
        Label size = new Label { AutoSize = true, Margin = new Padding(4, 10, 0, 0) };
        trim = new TrackBar { Maximum = Math.Max(0, result.Height - 24), Width = 145, Height = 30,
            TickStyle = TickStyle.None, AccessibleName = "裁剪底部" };
        trim.ValueChanged += delegate { UpdatePreview(size, true); };
        FlowLayoutPanel tools = Buttons(new Label { Text = "裁剪底部", AutoSize = true, Margin = new Padding(4, 10, 0, 0) }, trim, size);
        FlowLayoutPanel actions = Buttons(Button("复制", delegate { OutputResult("复制"); }),
            Button("保存", delegate { OutputResult("保存"); }), Button("固定", delegate { OutputResult("固定"); }), Button("关闭", Close));
        Controls.Add(viewport);
        Controls.Add(tools);
        Controls.Add(actions);
        ResumeLayout(true);
        UpdatePreview(size, false);
    }

    void UpdatePreview(Label size, bool bottom) {
        int width = Math.Max(1, Math.Min(result.Width, viewport.ClientSize.Width - SystemInformation.VerticalScrollBarWidth));
        int height = Math.Max(1, (int)Math.Round((double)TrimmedHeight * width / result.Width));
        preview.Size = new Size(width, height);
        viewport.AutoScrollPosition = new Point(0, bottom ? Math.Max(0, height - viewport.ClientSize.Height) : 0);
        size.Text = result.Width + " × " + TrimmedHeight + " px";
        preview.Invalidate();
    }

    void OutputResult(string action) {
        using (Bitmap cropped = result.Clone(new Rectangle(0, 0, result.Width, TrimmedHeight), PixelFormat.Format32bppArgb)) {
            if (Output.Execute(action, cropped, this)) Close();
        }
    }

    protected override void Dispose(bool disposing) {
        if (disposing && !closing) {
            closing = true;
            captureTimer.Dispose();
            image.Dispose();
            if (result != null) result.Dispose();
        }
        base.Dispose(disposing);
    }
}
