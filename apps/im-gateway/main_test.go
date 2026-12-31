package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

const taskID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const approvalID = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

type transport func(*http.Request) (*http.Response, error)

func (fn transport) RoundTrip(r *http.Request) (*http.Response, error) { return fn(r) }
func response(status int, body string) *http.Response {
	return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}
}
func setup(t *testing.T, fn transport) *gateway {
	return &gateway{server: "http://server", token: "token", botAPI: "http://fake-bot/", botName: "team_bot", secret: "test-secret", project: "demo",
		cursorFile: filepath.Join(t.TempDir(), "cursor"), chat: -100, botID: 123, users: map[int64]bool{42: true}, client: &http.Client{Transport: fn}}
}
func send(g *gateway, u update, secret string) int {
	data, _ := json.Marshal(u)
	req := httptest.NewRequest("POST", "/telegram", bytes.NewReader(data))
	req.Header.Set("X-Telegram-Bot-Api-Secret-Token", secret)
	w := httptest.NewRecorder()
	g.webhook(w, req)
	return w.Code
}
func incoming() *message {
	m := &message{ID: 70, Text: "@Team_Bot 显示构建版本", Date: time.Now().Unix(), Topic: 12}
	m.Chat.ID = -100
	m.From.ID = 42
	return m
}

func TestWebhook(t *testing.T) {
	total := 0
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		total++
		if r.Header.Get("Authorization") != "Bearer token" || r.Header.Get("X-Telegram-User") != "42" || r.Header.Get("Idempotency-Key") != "telegram:-100:70" {
			t.Error("wrong identity or idempotency")
		}
		var v struct {
			Source, Prompt string
			Telegram       origin
		}
		if json.NewDecoder(r.Body).Decode(&v) != nil || v.Source != "telegram" || v.Prompt != "显示构建版本" || v.Telegram.Topic != 12 {
			t.Error("invalid request")
		}
		return response(202, "{}"), nil
	})
	if send(g, update{Message: incoming()}, "wrong") != 401 {
		t.Error("unverified")
	}
	for _, change := range []func(*message){
		func(m *message) { m.Date -= 400 }, func(m *message) { m.Chat.ID = 99 }, func(m *message) { m.From.ID = 9 },
		func(m *message) { m.From.Bot = true }, func(m *message) { m.Text = "@team_bot_fake secret" },
	} {
		m := incoming()
		change(m)
		send(g, update{Message: m}, g.secret)
	}
	if total != 0 {
		t.Fatal("unauthorized call")
	}
	for range 2 {
		if send(g, update{Message: incoming()}, g.secret) != 200 {
			t.Error("not accepted")
		}
	}
	if total != 2 {
		t.Error("missing request")
	}
}

func TestGatewaySettings(t *testing.T) {
	for key, value := range map[string]string{
		"KEYMOTE_SERVER": "http://127.0.0.1:8765", "KEYMOTE_PROJECT": "demo",
		"KEYMOTE_GATEWAY_TOKEN": strings.Repeat("g", 32), "KEYMOTE_TELEGRAM_USERS": "42",
		"KEYMOTE_CURSOR": filepath.Join(t.TempDir(), "state"), "KEYMOTE_PREVIEW_ORIGIN": "",
		"TELEGRAM_CHAT": "-100", "TELEGRAM_BOT_NAME": "@Team_Bot",
		"TELEGRAM_BOT_TOKEN": "123:fixture", "TELEGRAM_WEBHOOK_SECRET": strings.Repeat("w", 32),
	} {
		t.Setenv(key, value)
	}
	g, err := settings()
	if err != nil || g.botID != 123 || !g.allowed(-100, user{ID: 42}) || g.previewOrigin != "" {
		t.Fatal("unexpected fixture configuration", err)
	}
	for key, invalid := range map[string]string{
		"KEYMOTE_SERVER": "http://example.net", "KEYMOTE_PREVIEW_ORIGIN": "https://site.invalid/path",
		"TELEGRAM_CHAT": "42", "TELEGRAM_WEBHOOK_SECRET": g.token,
		"TELEGRAM_BOT_TOKEN": "123:path/fragment", "KEYMOTE_TELEGRAM_USERS": "-100",
	} {
		t.Run(key, func(t *testing.T) {
			t.Setenv(key, invalid)
			if _, err := settings(); err == nil {
				t.Fatal("invalid configuration accepted")
			}
		})
	}
}

func TestTelegramContract(t *testing.T) {
	raw, err := os.ReadFile("../../docs/contracts/telegram-update.json")
	if err != nil {
		t.Fatal(err)
	}
	var u update
	if err := json.Unmarshal(raw, &u); err != nil {
		t.Fatal(err)
	}
	u.Message.Date = time.Now().Unix()
	want, err := os.ReadFile("../../docs/contracts/create-task.json")
	if err != nil {
		t.Fatal(err)
	}
	submitted := false
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		var expected, actual any
		if json.Unmarshal(want, &expected) != nil || json.NewDecoder(r.Body).Decode(&actual) != nil || !reflect.DeepEqual(expected, actual) {
			t.Fatal("different task payload")
		}
		submitted = true
		return response(202, "{}"), nil
	})
	if send(g, u, g.secret) != 200 || !submitted {
		t.Fatal("missing submission")
	}
}

func TestSharedContract(t *testing.T) {
	fixture, err := os.ReadFile("../../docs/contracts/task.sse")
	if err != nil {
		t.Fatal(err)
	}
	sent := 0
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "server" {
			return response(200, `{"project":"demo","id":"`+taskID+`","status":"succeeded"}`), nil
		}
		sent++
		data, _ := io.ReadAll(r.Body)
		if bytes.Contains(data, []byte("检查版本")) {
			t.Error("private output leaked")
		}
		return response(200, `{"ok":true}`), nil
	})
	for range 2 {
		cursor, err := g.load()
		if err != nil {
			t.Fatal(err)
		}
		if g.consume(context.Background(), bytes.NewReader(fixture), cursor) != io.EOF {
			t.Fatal("read failed")
		}
	}
	cursor, err := g.load()
	if sent != 2 || cursor != 7 || err != nil {
		t.Fatalf("%d %d %v", sent, cursor, err)
	}
	g.chat = -102
	if _, err := g.load(); err == nil {
		t.Error("cross-chat cursor")
	}
}

func TestLookupDoesNotSubmitOrDiscloseCode(t *testing.T) {
	var queries, replies int
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "server" {
			queries++
			if r.Method != "GET" || r.URL.Query().Get("prefix") != "aaaaaaaa" || r.Header.Get("X-Telegram-User") != "42" {
				t.Fatal("status command must be a scoped read")
			}
			return response(200, `{"items":[{"id":"`+taskID+`","status":"reviewing","project":"demo","prompt":"PRIVATE","telegram":{"chat":-100,"topic":12}}]}`), nil
		}
		replies++
		data, _ := io.ReadAll(r.Body)
		if !bytes.Contains(data, []byte("审核中")) || bytes.Contains(data, []byte("PRIVATE")) {
			t.Fatal("unsafe group status")
		}
		return response(200, `{"ok":true}`), nil
	})
	m := incoming()
	for _, text := range []string{"@team_bot 进度 #..", "@team_bot status", "@team_bot\n进度 #AAAAAAAA"} {
		m.Text = text
		send(g, update{Message: m}, g.secret)
	}
	m.Topic = 20
	send(g, update{Message: m}, g.secret)
	m.From.ID = 12
	send(g, update{Message: m}, g.secret)
	if queries != 2 || replies != 1 {
		t.Fatal("wrong lookup or reply count", queries, replies)
	}
}

func TestFailedDeliveryNeverAdvancesCursor(t *testing.T) {
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "server" {
			return response(200, `{"project":"demo","id":"`+taskID+`"}`), nil
		}
		return response(429, `{"ok":false,"parameters":{"retry_after":10}}`), nil
	})
	line := "data: " + `{"version":1,"project":"demo","status":"failed","taskId":"` + taskID + `","id":5,"event":{"type":"RUN_ERROR"}}` + "\n\n"
	if err := g.consume(context.Background(), strings.NewReader(line), 0); err != retryAfter(10) {
		t.Fatal(err)
	}
	if cursor, _ := g.load(); cursor != 0 {
		t.Fatal("lost delivery")
	}
	c, err := g.readCheckpoint()
	if err != nil || c.FailedID != 5 || c.Reason != "rate_limited" || c.Attempts != 1 || c.RetryAt <= time.Now().Unix() {
		t.Fatal("missing persistent retry details", c)
	}
	if err := g.deliver(context.Background(), event{Version: 1, Project: "other", TaskID: taskID}); err == nil {
		t.Fatal("project not enforced")
	}
}

func TestRollbackAndToolNotices(t *testing.T) {
	for _, fixture := range []string{"failure", "tool"} {
		raw, err := os.ReadFile("../../docs/contracts/" + fixture + ".sse")
		if err != nil {
			t.Fatal(err)
		}
		var notices []string
		g := setup(t, func(r *http.Request) (*http.Response, error) {
			if r.URL.Host == "server" {
				return response(200, `{"id":"`+taskID+`","project":"demo","rolledBack":true,"output":"PRIVATE"}`), nil
			}
			var msg struct{ Text string }
			if err := json.NewDecoder(r.Body).Decode(&msg); err != nil {
				t.Fatal(err)
			}
			notices = append(notices, msg.Text)
			return response(200, `{"ok":true}`), nil
		})
		if err := g.consume(context.Background(), bytes.NewReader(raw), 0); err != io.EOF {
			t.Fatal(err)
		}
		if len(notices) != 2 || strings.Contains(strings.Join(notices, " "), "PRIVATE") {
			t.Fatal("unexpected message count or unredacted notification", notices)
		}
		if (fixture == "failure") != strings.Contains(notices[1], "已回滚") {
			t.Fatal("incorrect rollback notification", notices)
		}
	}
}

func TestApprovals(t *testing.T) {
	approved := 0
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "fake-bot" {
			return response(200, `{"ok":true}`), nil
		}
		if r.Header.Get("X-Telegram-User") != "42" {
			t.Fatal("missing authenticated user")
		}
		if strings.HasSuffix(r.URL.Path, "/approvals") {
			approved++
			var p map[string]string
			if json.NewDecoder(r.Body).Decode(&p) != nil || p["decision"] != "approve" || p["approvalId"] != approvalID {
				t.Error("invalid approval")
			}
			return response(200, "{}"), nil
		}
		return response(200, fmt.Sprintf(`{"id":"%s","project":"demo","status":"awaiting_approval","expiresAt":%d,"artifact":{"approvalId":"%s","environment":"local-rehearsal"}}`, taskID, time.Now().Unix()+90, approvalID)), nil
	})
	q := callback{ID: "q", From: user{ID: 42}, Message: *incoming()}
	q.Data = button("a", taskID, approvalID)
	q.Message.From = user{ID: 999, Bot: true}
	send(g, update{Callback: &q}, g.secret)
	q.Message.From = user{ID: 123, Bot: true}
	for _, data := range []string{"invalid", button("a", taskID, taskID), button("a", taskID, approvalID)} {
		q.Data = data
		if send(g, update{Callback: &q}, g.secret) != 200 {
			t.Fatal("callback failed")
		}
	}
	if approved != 1 {
		t.Fatal("stale callback accepted")
	}
}

func TestPreviewIsOptInAndScopedToRehearsal(t *testing.T) {
	var notice struct {
		Text    string
		Options struct {
			Disabled bool `json:"is_disabled"`
		} `json:"link_preview_options"`
	}
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		if r.URL.Host == "server" {
			return response(200, fmt.Sprintf(`{"id":"%s","project":"demo","status":"awaiting_approval",
				"validationPassed":true,"expiresAt":%d,"artifact":{"approvalId":"%s","environment":"local-rehearsal"}}`,
				taskID, time.Now().Unix()+600, approvalID)), nil
		}
		if err := json.NewDecoder(r.Body).Decode(&notice); err != nil {
			t.Fatal(err)
		}
		return response(200, `{"ok":true}`), nil
	})
	e := event{Version: 1, TaskID: taskID, Project: g.project, Status: "awaiting_approval"}
	e.Event.Type, e.Event.Name = "CUSTOM", "task.status"
	if err := g.deliver(context.Background(), e); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(notice.Text, "/v1/previews/") || !strings.Contains(notice.Text, "截止") {
		t.Fatal("wrong default preview policy")
	}
	g.previewOrigin = "https://preview.invalid"
	if err := g.deliver(context.Background(), e); err != nil {
		t.Fatal(err)
	}
	if !notice.Options.Disabled || !strings.Contains(notice.Text, g.previewOrigin+"/v1/previews/"+taskID+"/"+approvalID) {
		t.Fatal("expected the scoped preview with Telegram link previews disabled")
	}
}

func TestLocalRehearsal(t *testing.T) {
	server := os.Getenv("KEYMOTE_TEST_URL")
	if !strings.HasPrefix(server, "http://127.0.0.1:") {
		t.Skip("run via make smoke-gateway")
	}
	cross := os.Getenv("KEYMOTE_TEST_CROSS") == "1"
	phase := os.Getenv("KEYMOTE_TEST_RELAY_PHASE")
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Second)
	defer cancel()
	var lock sync.Mutex
	var notices []string
	buttons := make(chan string, 2)
	done := make(chan struct{}, 2)
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != "fake-bot" {
			if "http://"+r.URL.Host != server {
				return nil, fmt.Errorf("non-local access denied")
			}
			return http.DefaultTransport.RoundTrip(r)
		}
		if r.URL.Path == "/sendMessage" {
			var msg struct {
				Text   string
				Topic  int `json:"message_thread_id"`
				Markup struct {
					Keys [][]map[string]string `json:"inline_keyboard"`
				} `json:"reply_markup"`
			}
			if err := json.NewDecoder(r.Body).Decode(&msg); err != nil {
				return nil, err
			}
			if (!cross && msg.Topic != 12) || (cross && msg.Topic != 0) {
				t.Error("missing topic")
			}
			lock.Lock()
			if strings.Contains(msg.Text, "排队中") {
				if cross || !strings.Contains(msg.Text, "#") {
					t.Error("invalid queue receipt")
				}
			} else {
				notices = append(notices, msg.Text)
			}
			lock.Unlock()
			if len(msg.Markup.Keys) > 0 {
				buttons <- msg.Markup.Keys[0][0]["callback_data"]
			}
			if strings.Contains(msg.Text, "已完成") {
				done <- struct{}{}
			}
		}
		return response(200, `{"ok":true}`), nil
	})
	g.token = os.Getenv("KEYMOTE_TEST_GATEWAY_TOKEN")
	g.server = server
	g.project = os.Getenv("KEYMOTE_TEST_PROJECT")
	if phase != "" {
		g.cursorFile = os.Getenv("KEYMOTE_TEST_CURSOR")
	}
	cursor, err := g.load()
	if err != nil || (phase == "replay") != (cursor > 0) {
		t.Fatalf("wrong initial cursor %d: %v", cursor, err)
	}
	streamErr := make(chan error, 1)
	go func() { streamErr <- g.subscribe(ctx, cursor) }()
	defer func() { cancel(); <-streamErr }()
	if phase == "replay" {
		select {
		case <-done:
			lock.Lock()
			defer lock.Unlock()
			if len(notices) != 1 || !strings.Contains(notices[0], "已完成") {
				t.Fatal("expected only the missing completion", notices)
			}
			t.Log("replayed after", cursor, notices)
		case <-ctx.Done():
			t.Fatal("missing replay")
		}
		return
	}
	if !cross {
		for range 2 {
			if send(g, update{Message: incoming()}, g.secret) != 200 {
				t.Fatal("task submission failed")
			}
		}
	}
	select {
	case data := <-buttons:
		if phase == "submit" {
			lock.Lock()
			defer lock.Unlock()
			if len(notices) != 2 || data == "" {
				t.Fatal("missing approval card", notices)
			}
			t.Log("stopping gateway at approval", notices)
			return
		}
		q := callback{ID: "q", From: user{ID: 42}, Message: *incoming(), Data: data}
		q.Message.From = user{ID: 123, Bot: true}
		if send(g, update{Callback: &q}, g.secret) != 200 {
			t.Fatal("approval failed")
		}
	case <-ctx.Done():
		t.Fatal("no approval")
	}
	select {
	case <-done:
	case <-ctx.Done():
		t.Fatal("release missing")
	}
	lock.Lock()
	defer lock.Unlock()
	if len(notices) != 3 || !strings.Contains(notices[1], "版本页检查通过") || !strings.Contains(notices[1], "截止") {
		t.Fatal(notices)
	}
	t.Log(notices)
}
