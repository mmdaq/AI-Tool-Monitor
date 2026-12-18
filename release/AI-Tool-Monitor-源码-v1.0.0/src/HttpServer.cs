using System;
using System.IO;
using System.Net;
using System.Text;
using System.Threading;

// 本地面板 HTTP 服务：HttpListener，只绑 127.0.0.1
static class HttpServer
{
    static HttpListener listener;
    static Thread th;
    static Engine E;
    static string htmlCache;

    public static int Start(Engine e, int wantPort)
    {
        E = e;
        for (int p = wantPort; p < wantPort + 30; p++)
        {
            try
            {
                HttpListener l = new HttpListener();
                l.Prefixes.Add("http://127.0.0.1:" + p + "/");
                l.Start();
                listener = l;
                th = new Thread(new ThreadStart(Loop));
                th.IsBackground = true;
                th.Start();
                return p;
            }
            catch { try { if (listener != null) listener.Close(); } catch { } listener = null; }
        }
        return 0;
    }

    public static void Stop()
    {
        try { if (listener != null) { listener.Stop(); listener.Close(); } } catch { }
    }

    static void Loop()
    {
        while (true)
        {
            HttpListenerContext ctx;
            try { ctx = listener.GetContext(); } catch { return; }
            try { Handle(ctx); }
            catch { try { Write(ctx, 500, "{\"ok\":false}"); } catch { } }
        }
    }

    static void Write(HttpListenerContext ctx, int code, string body, string ctype)
    {
        try
        {
            byte[] buf = Encoding.UTF8.GetBytes(body);
            ctx.Response.StatusCode = code;
            ctx.Response.ContentType = ctype;
            ctx.Response.Headers["Cache-Control"] = "no-store";
            ctx.Response.ContentLength64 = buf.Length;
            ctx.Response.OutputStream.Write(buf, 0, buf.Length);
            ctx.Response.OutputStream.Close();
        }
        catch { }
    }

    static void Write(HttpListenerContext ctx, int code, string body)
    {
        Write(ctx, code, body, "application/json; charset=utf-8");
    }

    static string Html()
    {
        if (htmlCache != null) return htmlCache;
        try
        {
            if (File.Exists(E.HtmlPath))
            {
                htmlCache = File.ReadAllText(E.HtmlPath, Encoding.UTF8);
                return htmlCache;
            }
        }
        catch { }
        try
        {
            Stream s = typeof(HttpServer).Assembly.GetManifestResourceStream("WebPage");
            if (s != null)
            {
                using (StreamReader sr = new StreamReader(s, Encoding.UTF8))
                    htmlCache = sr.ReadToEnd();
                return htmlCache;
            }
        }
        catch { }
        htmlCache = "<html><body style='font-family:Segoe UI;background:#0d1117;color:#e6edf3'>" +
                    "<h2>面板文件缺失</h2><p>dashboard.html 不在程序目录里。</p></body></html>";
        return htmlCache;
    }

    static bool OriginOk(HttpListenerContext ctx)
    {
        string org = ctx.Request.Headers["Origin"];
        if (org == null || org.Length == 0) return true;
        int port = E.Port;
        return org == "http://127.0.0.1:" + port || org == "http://localhost:" + port;
    }

    static bool AuthOk(HttpListenerContext ctx)
    {
        if (!OriginOk(ctx)) return false;
        string t = ctx.Request.QueryString["t"];
        return t != null && t == E.Token;
    }

    static void Handle(HttpListenerContext ctx)
    {
        string path = ctx.Request.Url.AbsolutePath;
        if (path == "/" || path == "/index.html")
        {
            Write(ctx, 200, Html(), "text/html; charset=utf-8");
            return;
        }
        if (path == "/api/snapshot")
        {
            Write(ctx, 200, E.Json);
            return;
        }
        if (path == "/ping")
        {
            Write(ctx, 200, "pong", "text/plain; charset=utf-8");
            return;
        }
        if (path == "/favicon.ico")
        {
            Write(ctx, 204, "");
            return;
        }
        bool isPost = ctx.Request.HttpMethod == "POST";
        if (path == "/kill")
        {
            if (!isPost) { Write(ctx, 405, "{\"ok\":false,\"text\":\"只接受 POST\"}"); return; }
            if (!AuthOk(ctx)) { Write(ctx, 403, "{\"ok\":false,\"text\":\"口令不正确\"}"); return; }
            int pid;
            if (!int.TryParse(ctx.Request.QueryString["pid"], out pid) || pid <= 0)
            {
                Write(ctx, 400, "{\"ok\":false,\"text\":\"缺少 pid\"}");
                return;
            }
            string r = E.Kill(pid, ctx.Request.QueryString["force"] == "1");
            bool ok = E.LastEvent != null && E.LastEvent.Ok;
            Write(ctx, 200, "{\"ok\":" + (ok ? "true" : "false") + ",\"text\":\"" + Engine.JsStr(r) + "\"}");
            return;
        }
        if (path == "/set")
        {
            if (!isPost) { Write(ctx, 405, "{\"ok\":false,\"text\":\"只接受 POST\"}"); return; }
            if (!AuthOk(ctx)) { Write(ctx, 403, "{\"ok\":false,\"text\":\"口令不正确\"}"); return; }
            int sec;
            if (!int.TryParse(ctx.Request.QueryString["threshold"], out sec) || sec < 0)
            {
                Write(ctx, 400, "{\"ok\":false,\"text\":\"阈值不合法\"}");
                return;
            }
            E.SetThreshold(sec);
            Write(ctx, 200, "{\"ok\":true,\"thresholdMin\":" + E.Cfg.IdleMinutes + "}");
            return;
        }
        if (path == "/ignore")
        {
            if (!isPost) { Write(ctx, 405, "{\"ok\":false,\"text\":\"只接受 POST\"}"); return; }
            if (!AuthOk(ctx)) { Write(ctx, 403, "{\"ok\":false,\"text\":\"口令不正确\"}"); return; }
            string key = ctx.Request.QueryString["ignore"];
            bool on = ctx.Request.QueryString["on"] == "1";
            E.SetIgnore(key, on);
            Write(ctx, 200, "{\"ok\":true,\"ignored\":" + E.IgnoreJson() + "}");
            return;
        }
        Write(ctx, 404, "{\"ok\":false,\"text\":\"not found\"}");
    }
}
