// Package joinlink serves the invite links the app shares from the lobby:
// https://<server>/join/<CODE>.
//
// On an iPhone with the app installed, iOS opens those links in the app
// (a universal link), which fills in the code on the Join sheet. iOS decides
// that from the apple-app-site-association file served here. Anyone else
// lands on a small page with the code and, if configured, a link to get the
// app.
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
  a.button { display: inline-block; margin-top: 24px; padding: 14px 28px; border-radius: 12px;
             background: #0a84ff; color: #fff; text-decoration: none; font-weight: 600; }
  @media (prefers-color-scheme: dark) { body { background: #000; color: #fff; } .muted { color: #98989d; } }
</style>
</head>
<body>
<main>
<h1>Chain of Command</h1>
{{if .Code}}
<p class="muted">You're invited to join game</p>
<div class="code">{{.Code}}</div>
<p>Open the Chain of Command app, tap <strong>Join Game</strong>, and enter this code.</p>
{{if .DownloadURL}}<a class="button" href="{{.DownloadURL}}">Get the app</a>{{end}}
{{else}}
<p>That link doesn't contain a valid room code.</p>
{{end}}
</main>
</body>
</html>
`))

type pageData struct {
	Code        string
	DownloadURL string
}

// joinPage is the fallback for anyone the link didn't open the app for.
// It doesn't check whether the room exists: rooms come and go, and the app
// reports a missing room when the player tries to join.
func joinPage(downloadURL string) gin.HandlerFunc {
	return func(c *gin.Context) {
		code, ok := room.NormalizeCode(c.Param("code"))
		status := http.StatusOK
		if !ok {
			code, status = "", http.StatusNotFound
		}
		c.Header("Content-Type", "text/html; charset=utf-8")
		c.Status(status)
		_ = page.Execute(c.Writer, pageData{Code: code, DownloadURL: downloadURL})
	}
}
