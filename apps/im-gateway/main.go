// Telegram webhook and event relay. Server-managed project routes are opt-in.
package main

import (
	"context"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode"
)

type user struct {
	ID  int64 `json:"id"`
	Bot bool  `json:"is_bot"`
}
type message struct {
	ID   int64 `json:"message_id"`
	From user  `json:"from"`
	Chat struct {
		ID int64 `json:"id"`
	} `json:"chat"`
	Text       string           `json:"text"`
	Date       int64            `json:"date"`
	Topic      int64            `json:"message_thread_id"`
	SenderChat *json.RawMessage `json:"sender_chat"`
}
type callback struct {
	ID      string  `json:"id"`
	From    user    `json:"from"`
	Message message `json:"message"`
	Data    string  `json:"data"`
}
type update struct {
	Message  *message  `json:"message"`
	Callback *callback `json:"callback_query"`
}
type origin struct {
	Chat    int64 `json:"chat"`
	Message int64 `json:"message"`
	Topic   int64 `json:"topic"`
}
type task struct {
	ID, Project, Status         string
	ProjectID, TeamID, TeamName string
	Telegram                    *origin
	Artifact                    struct{ ApprovalID, Commit, Digest, Environment string }
	ValidationPassed            bool
	ReviewOutcome               string
	RolledBack                  bool
	ExpiresAt                   int64
}
type gateway struct {
	server, token, botAPI, botName, secret, project, cursorFile string
	previewOrigin                                               string
	chat, botID                                                 int64
	users                                                       map[int64]bool
	client                                                      *http.Client
	sink                                                        eventSink
	multi                                                       bool
	serverID                                                    string
	binding                                                     channelBinding
}
type statusError int

func (s statusError) Error() string { return fmt.Sprintf("remote HTTP %d", s) }

func (g *gateway) allowed(chat int64, u user) bool {
	return (chat == g.chat || (g.multi && chat < 0)) && u.ID > 0 && !u.Bot && g.users[u.ID]
}

func (g *gateway) webhook(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if subtle.ConstantTimeCompare([]byte(r.Header.Get("X-Telegram-Bot-Api-Secret-Token")), []byte(g.secret)) != 1 {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var u update
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 128<<10)).Decode(&u); err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()
	var err error
	switch {
	case u.Callback != nil:
		err = g.respond(ctx, *u.Callback)
	case u.Message != nil:
		m := u.Message
		age := time.Now().Unix() - m.Date
		if !g.allowed(m.Chat.ID, m.From) || m.SenderChat != nil || m.ID <= 0 || age > 300 || age < -30 {
			return
		}
		text := strings.TrimSpace(m.Text)
		end := strings.IndexFunc(text, unicode.IsSpace)
		if end < 0 || !strings.EqualFold(text[:end], "@"+g.botName) {
			return
		}
		rest := strings.TrimSpace(text[end:])
		if g.multi {
			g, err = g.forUser(ctx, m.Chat.ID, m.Topic, m.From.ID, false)
			if err != nil {
				if err != statusError(404) && err != statusError(403) {
					w.WriteHeader(http.StatusServiceUnavailable)
				}
				return
			}
		}
		fields := strings.Fields(rest)
		if len(fields) > 0 && (fields[0] == "进度" || strings.EqualFold(fields[0], "status")) {
			if len(fields) == 2 {
				err = g.lookup(ctx, *m, strings.TrimPrefix(strings.ToLower(fields[1]), "#"))
			}
		} else if rest != "" {
			payload := map[string]any{"source": "telegram", "project": g.project, "prompt": rest,
				"telegram": origin{m.Chat.ID, m.ID, m.Topic}}
			key := fmt.Sprintf("telegram:%d:%d", m.Chat.ID, m.ID)
			var t task
			if g.multi {
				delete(payload, "project")
				payload["teamId"] = g.binding.TeamID
				key = fmt.Sprintf("telegram:%d:%d:%d", m.Chat.ID, m.Topic, m.ID)
			}
			err = g.call(ctx, g.taskPath(), payload, m.From.ID, key, &t)
		}
	}
	if err != nil {
		var code statusError
		if errors.As(err, &code) && (code == 403 || code == 404 || code == 409 || code == 422) {
			log.Printf("Webhook rejected (%d)", code)
			return
		}
		log.Print("Webhook temporarily unavailable")
		w.WriteHeader(http.StatusServiceUnavailable)
	}
}

func (g *gateway) lookup(ctx context.Context, m message, prefix string) error {
	if len(prefix) < 8 || len(prefix) > 32 || strings.Trim(prefix, "0123456789abcdef") != "" {
		return nil
	}
	var page struct{ Items []task }
	if err := g.call(ctx, g.taskPath()+"?limit=2&prefix="+prefix, nil, m.From.ID, "", &page); err != nil {
		return err
	}
	text := "没有唯一匹配的任务，请核对编号。"
	if len(page.Items) == 1 {
		t := page.Items[0]
		if !g.matches(t) || !strings.HasPrefix(t.ID, prefix) ||
			(t.Telegram != nil && (t.Telegram.Chat != g.chat || t.Telegram.Topic != m.Topic)) {
			return nil
		}
		status := map[string]string{"queued": "排队中", "planning": "规划中", "coding": "编码中",
			"reviewing": "审核中", "building": "构建中", "approved": "审批通过", "deploying": "部署中",
			"awaiting_device": "等待 Mac", "cancelling": "取消中", "finishing": "正在完成"}[t.Status]
		if status == "" {
			status = labels[t.Status]
		}
		if status == "" {
			status = "状态待确认"
		}
		text = fmt.Sprintf("%s · #%s · %s", g.label(t), prefix, status)
		if t.ReviewOutcome == "passed" {
			text += " · 审核通过"
		}
		if t.ReviewOutcome == "changes_requested" {
			text += " · 要求修改"
		}
	}
	payload := map[string]any{"chat_id": g.chat, "text": text, "reply_parameters": map[string]any{"message_id": m.ID}}
	if m.Topic > 0 {
		payload["message_thread_id"] = m.Topic
	}
	return g.telegram(ctx, "sendMessage", payload)
}

func (g *gateway) call(ctx context.Context, path string, body any, uid int64, key string, result any) error {
	method := http.MethodGet
	var data []byte
	if body != nil {
		method = http.MethodPost
		var err error
		data, err = json.Marshal(body)
		if err != nil {
			return err
		}
	}
	req, err := http.NewRequestWithContext(ctx, method, g.server+path, strings.NewReader(string(data)))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+g.token)
	req.Header.Set("Content-Type", "application/json")
	if g.multi && g.binding.Version > 0 {
		req.Header.Set("X-Telegram-Chat", strconv.FormatInt(g.binding.Chat, 10))
		req.Header.Set("X-Telegram-Topic", strconv.FormatInt(g.binding.Topic, 10))
		req.Header.Set("X-Telegram-Binding", strconv.FormatInt(g.binding.Version, 10))
	}
	if uid != 0 {
		req.Header.Set("X-Telegram-User", strconv.FormatInt(uid, 10))
	}
	if key != "" {
		req.Header.Set("Idempotency-Key", key)
	}
	resp, err := g.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		return statusError(resp.StatusCode)
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 2<<20)).Decode(result)
}

// Pack two UUIDs into a Telegram callback (maximum 64 bytes).
func button(action, id, approval string) string {
	raw, err := hex.DecodeString(id + approval)
	if err != nil || len(raw) != 32 {
		return ""
	}
	return action + base64.RawURLEncoding.EncodeToString(raw)
}

func (g *gateway) respond(ctx context.Context, q callback) error {
	if !g.allowed(q.Message.Chat.ID, q.From) || len(q.Data) != 44 || !q.Message.From.Bot || q.Message.From.ID != g.botID || q.ID == "" {
		return nil
	}
	raw, err := base64.RawURLEncoding.DecodeString(q.Data[1:])
	if err != nil || len(raw) != 32 {
		return nil
	}
	decision := map[byte]string{'a': "approve", 'r': "reject"}[q.Data[0]]
	if decision == "" {
		return nil
	}
	if g.multi {
		g, err = g.forUser(ctx, q.Message.Chat.ID, q.Message.Topic, q.From.ID, true)
		if err != nil {
			return err
		}
	}
	path := g.taskPath() + "/" + hex.EncodeToString(raw[:16])
	var t task
	err = g.call(ctx, path, nil, q.From.ID, "", &t)
	text := "审批已失效或无权限"
	if err == nil && g.matches(t) && t.ID == hex.EncodeToString(raw[:16]) &&
		(t.Telegram == nil || (t.Telegram.Chat == g.chat && t.Telegram.Topic == q.Message.Topic)) &&
		t.Status == "awaiting_approval" && t.ExpiresAt > time.Now().Unix() &&
		t.Artifact.ApprovalID == hex.EncodeToString(raw[16:]) && t.Artifact.Environment == "local-rehearsal" {
		payload := map[string]string{"approvalId": t.Artifact.ApprovalID, "commit": t.Artifact.Commit,
			"environment": t.Artifact.Environment, "digest": t.Artifact.Digest, "decision": decision}
		decisionPath := path + "/approvals"
		if g.multi {
			if !t.ValidationPassed {
				return statusError(409)
			}
			delete(payload, "approvalId")
			payload["taskId"] = t.ID
			decisionPath = "/v2/projects/" + g.binding.ProjectID + "/approvals/" + t.Artifact.ApprovalID + "/decisions"
		}
		err = g.call(ctx, decisionPath, payload, q.From.ID, "", &t)
		if err == nil {
			text = "已记录本地演练审批"
		}
	}
	if err != nil && err != statusError(403) && err != statusError(409) && err != statusError(404) {
		return err
	}
	return g.telegram(ctx, "answerCallbackQuery", map[string]any{"callback_query_id": q.ID, "text": text})
}

func settings() (*gateway, error) {
	env := os.Getenv
	multi := env("KEYMOTE_MULTIPROJECT") == "1"
	chat, err := strconv.ParseInt(env("TELEGRAM_CHAT"), 10, 64)
	if !multi && (err != nil || chat >= 0) {
		return nil, errors.New("configure one group TELEGRAM_CHAT")
	}
	g := &gateway{server: strings.TrimRight(env("KEYMOTE_SERVER"), "/"), token: env("KEYMOTE_GATEWAY_TOKEN"),
		botName: strings.TrimPrefix(env("TELEGRAM_BOT_NAME"), "@"), secret: env("TELEGRAM_WEBHOOK_SECRET"),
		project: env("KEYMOTE_PROJECT"), cursorFile: env("KEYMOTE_CURSOR"), chat: chat, users: map[int64]bool{},
		client: &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
	if multi {
		g.multi, g.project, g.chat = true, "v2", 0
		if g.cursorFile != "" {
			g.cursorFile += ".v2"
		}
	}
	u, err := url.Parse(g.server)
	if err != nil || u.User != nil || u.Hostname() == "" || u.Path != "" || u.RawQuery != "" || u.Fragment != "" ||
		!(u.Scheme == "https" || (u.Scheme == "http" && (u.Hostname() == "127.0.0.1" || u.Hostname() == "localhost"))) {
		return nil, errors.New("configure KEYMOTE_SERVER with HTTPS or loopback HTTP")
	}
	if g.previewOrigin = strings.TrimRight(env("KEYMOTE_PREVIEW_ORIGIN"), "/"); g.previewOrigin != "" {
		preview, err := url.Parse(g.previewOrigin)
		if err != nil || preview.Scheme != "https" || preview.Hostname() == "" || preview.User != nil ||
			preview.Path != "" || preview.RawQuery != "" || preview.ForceQuery || preview.Fragment != "" {
			return nil, errors.New("configure an HTTPS origin without a path for rehearsal previews")
		}
	}
	for _, s := range strings.Split(env("KEYMOTE_TELEGRAM_USERS"), ",") {
		id, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
		if err != nil || id <= 0 {
			return nil, errors.New("configure KEYMOTE_TELEGRAM_USERS")
		}
		g.users[id] = true
	}
	key := env("TELEGRAM_BOT_TOKEN")
	botID, credential, found := strings.Cut(key, ":")
	g.botID, err = strconv.ParseInt(botID, 10, 64)
	if !found || err != nil || g.botID <= 0 || credential == "" || strings.ContainsAny(key, "/?#") ||
		len(g.secret) < 24 || len(g.token) < 24 || g.botName == "" || g.project == "" || g.cursorFile == "" {
		return nil, errors.New("missing Telegram or server settings")
	}
	if g.secret == g.token || g.secret == key || g.token == key {
		return nil, errors.New("use separate bot, webhook and gateway credentials")
	}
	g.botAPI = "https://api.telegram.org/bot" + key + "/"
	return g, nil
}

func main() {
	g, err := settings()
	if err != nil {
		log.Fatal(err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if g.multi {
		pin, cancel := context.WithTimeout(ctx, 12*time.Second)
		err = g.pinServer(pin)
		cancel()
		if err != nil {
			log.Fatal("could not verify server identity and project routes")
		}
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/telegram", g.webhook)
	srv := http.Server{Addr: "127.0.0.1:8787", Handler: mux, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 20 * time.Second}
	go g.follow(ctx)
	go func() { <-ctx.Done(); _ = srv.Close() }()
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatal(err)
	}
}
