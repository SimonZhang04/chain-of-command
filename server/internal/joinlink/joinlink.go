// Package joinlink serves the invite links the app shares from the lobby:
// https://<server>/join/<CODE>.
//
// On an iPhone with the app installed, iOS opens those links in the app
// (a universal link), which joins the room. iOS decides that from the
// apple-app-site-association file served here. If iOS opens the page instead
// (app not installed, or the association not yet verified), its "Open in
// app" button uses the app's own URL scheme, chainofcommand://join/<CODE>.
package joinlink

import (
	"html/template"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/SimonZhang04/chain-of-command/server/internal/room"
)

// AASAPath is where iOS looks for the app-site-association file.
const AASAPath = "/.well-known/apple-app-site-association"

// JoinPathPrefix is the path of an invite link, before the room code.
const JoinPathPrefix = "/join/"

// AppURLPrefix opens the app at a room (CFBundleURLTypes in the iOS app).
const AppURLPrefix = "chainofcommand://join/"

// Options configures the link handlers.
type Options struct {
	// AppIDs are "<TeamID>.<bundle ID>" values allowed to open join links.
	// Empty serves no apps (links then always open the web page).
	AppIDs []string
	// DownloadURL, if set, is linked from the web page as "Get the app"
	// (e.g. the TestFlight public link).
	DownloadURL string
}

// Register adds the AASA file and the /join/:code page to r.
func Register(r gin.IRoutes, opts Options) {
	r.GET(AASAPath, aasa(opts.AppIDs))
	r.GET(JoinPathPrefix+":code", joinPage(opts.DownloadURL))
}

// aasa serves the file that tells iOS which app opens /join/* links.
func aasa(appIDs []string) gin.HandlerFunc {
	if appIDs == nil {
		appIDs = []string{}
	}
	body := gin.H{
		"applinks": gin.H{
			"details": []gin.H{{
				"appIDs":     appIDs,
				"components": []gin.H{{"/": JoinPathPrefix + "*", "comment": "Room invites"}},
			}},
		},
	}
	return func(c *gin.Context) {
		// Must be served as JSON, without redirects (Apple's requirement).
		c.JSON(http.StatusOK, body)
	}
}

var page = template.Must(template.New("join").Parse(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{if .Code}}Join game {{.Code}}{{else}}Room not found{{end}} · Chain of Command</title>
<style>
  body { font-family: -apple-system, system-ui, sans-serif; margin: 0; padding: 48px 24px;
         text-align: center; color: #1c1c1e; background: #f2f2f7; }
  main { max-width: 420px; margin: 0 auto; }
  .code { font: 700 56px ui-monospace, Menlo, monospace; letter-spacing: 8px; margin: 16px 0; }
  .muted { color: #6c6c70; }
  a.button { display: block; margin: 24px auto 0; max-width: 280px; padding: 14px 28px; border-radius: 12px;
             background: #0a84ff; color: #fff; text-decoration: none; font-weight: 600; }
  a.secondary { display: inline-block; margin-top: 16px; color: #0a84ff; text-decoration: none; }
  @media (prefers-color-scheme: dark) { body { background: #000; color: #fff; } .muted { color: #98989d; } }
</style>
</head>
<body>
<main>
<h1>Chain of Command</h1>
{{if .Code}}
<p class="muted">You're invited to join game</p>
<div class="code">{{.Code}}</div>
<a class="button" href="{{.AppURL}}">Open in app</a>
{{if .DownloadURL}}<a class="secondary" href="{{.DownloadURL}}">Don't have the app? Get it</a>{{end}}
<p class="muted">Or open Chain of Command, tap <strong>Join Game</strong>, and enter this code.</p>
{{else}}
<p>That link doesn't contain a valid room code.</p>
{{end}}
</main>
</body>
</html>
`))

type pageData struct {
	Code string
	// AppURL is chainofcommand://join/CODE. html/template blocks unknown
	// URL schemes, so it's marked safe; Code is validated first.
	AppURL      template.URL
	DownloadURL string
}

// joinPage is the fallback for anyone the link didn't open the app for.
// It doesn't check whether the room exists: rooms come and go, and the app
// reports a missing room when the player tries to join.
func joinPage(downloadURL string) gin.HandlerFunc {
	return func(c *gin.Context) {
		data := pageData{DownloadURL: downloadURL}
		status := http.StatusNotFound
		if code, ok := room.NormalizeCode(c.Param("code")); ok {
			// Safe: a normalized code is exactly four letters from CodeAlphabet.
			data.Code, data.AppURL, status = code, template.URL(AppURLPrefix+code), http.StatusOK
		}
		c.Header("Content-Type", "text/html; charset=utf-8")
		c.Status(status)
		_ = page.Execute(c.Writer, data)
	}
}
