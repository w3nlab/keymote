package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type event struct {
	ID                      int64
	Version                 int
	TaskID, Project, Status string
	ProjectID, TeamID       string
	Targets                 []deliveryTarget
	Event                   struct{ Type, Name string }
}

// A future platform adapter can share SSE replay and acknowledgement.
type eventSink interface {
	deliver(context.Context, event) error
}

type checkpoint struct {
	Project   string
	PartialID int64
	Delivered []deliveryTarget
	Chat      int64
	Cursor    int64
	UpdatedAt int64
	FailedID  int64  `json:",omitempty"`
	Attempts  int    `json:",omitempty"`
	RetryAt   int64  `json:",omitempty"`
	Reason    string `json:",omitempty"`
}

func (g *gateway) load() (int64, error) {
	c, err := g.readCheckpoint()
	return c.Cursor, err
}

func (g *gateway) readCheckpoint() (checkpoint, error) {
	raw, err := os.ReadFile(g.cursorFile)
	if os.IsNotExist(err) {
		return checkpoint{Project: g.project, Chat: g.chat}, nil
	}
	if err != nil {
		return checkpoint{}, err
	}
	var c checkpoint
	if json.Unmarshal(raw, &c) != nil || c.Project != g.project || c.Chat != g.chat || c.Cursor < 0 {
		return checkpoint{}, errors.New("cursor belongs to a different project or chat")
	}
	return c, nil
}

func (g *gateway) save(c checkpoint) error {
	c.UpdatedAt = time.Now().Unix()
	dir := filepath.Dir(g.cursorFile)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".cursor-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(c)
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), g.cursorFile)
}

func (g *gateway) telegram(ctx context.Context, method string, payload map[string]any) error {
	raw, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, g.botAPI+method, strings.NewReader(string(raw)))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := g.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	var result struct {
		OK         bool
		Parameters struct {
			Retry int `json:"retry_after"`
		}
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result); err != nil {
		return err
	}
	if resp.StatusCode == 429 && result.Parameters.Retry > 0 {
		return retryAfter(min(result.Parameters.Retry, 3600))
	}
	if resp.StatusCode/100 != 2 || !result.OK {
		return statusError(resp.StatusCode)
	}
	return nil
}

type retryAfter int

func (retryAfter) Error() string { return "rate limited" }

var labels = map[string]string{"queued": "已接收，排队中", "planning": "开始执行", "succeeded": "已完成", "failed": "执行失败", "awaiting_approval": "待人工审批",
	"needs_attention": "需人工处理", "expired": "已过期", "cancelled": "已取消", "rejected": "已拒绝", "revoked": "已撤销批准"}

func (g *gateway) deliver(ctx context.Context, e event) error {
	if g.multi {
		return g.deliverProjects(ctx, e)
	}
	if e.Project != g.project || e.Version != 1 || !validID(e.TaskID) {
		return errors.New("invalid event envelope")
	}
	return g.deliverTask(ctx, e)
}

func (g *gateway) deliverTask(ctx context.Context, e event) error {
	if e.Event.Type != "RUN_STARTED" && e.Event.Type != "RUN_FINISHED" && e.Event.Type != "RUN_ERROR" &&
		!(e.Event.Type == "CUSTOM" && e.Event.Name == "task.status") {
		return nil
	}
	title, deliver := labels[e.Status]
	if !deliver {
		return nil
	}
	var t task
	if err := g.call(ctx, g.taskPath()+"/"+e.TaskID, nil, 0, "", &t); err != nil {
		if g.multi && (err == statusError(404) || err == statusError(403)) {
			return nil
		}
		return err
	}
	if !g.matches(t) || t.ID != e.TaskID {
		return errors.New("incorrect task binding")
	}
	if e.Status == "queued" && (t.Telegram == nil || t.Status != "queued") {
		return nil
	}
	msg := map[string]any{"chat_id": g.chat}
	if g.multi && g.binding.Topic > 0 {
		msg["message_thread_id"] = g.binding.Topic
	}
	if src := t.Telegram; src != nil {
		if src.Chat != g.chat {
			return nil
		}
		if src.Topic > 0 {
			msg["message_thread_id"] = src.Topic
		}
		msg["reply_parameters"] = map[string]any{"message_id": src.Message, "allow_sending_without_reply": true}
	}
	text := fmt.Sprintf("%s · #%s · %s", g.label(t), e.TaskID[:8], title)
	if e.Status == "failed" && t.RolledBack {
		text += " · 本地演练已回滚"
	}
	if e.Status == "awaiting_approval" {
		if t.Status != e.Status || t.ExpiresAt <= time.Now().Unix() {
			return nil
		}
		a := t.Artifact
		if g.multi && a.ApprovalID == "" {
			msg["text"] = text + "\n请在 Keymote 核对并审批本次资产操作。"
			return g.telegram(ctx, "sendMessage", msg)
		}
		if a.Environment != "local-rehearsal" {
			return errors.New("unrecognized approval target")
		}
		if !t.ValidationPassed || len(a.ApprovalID) != 32 || strings.Trim(a.ApprovalID, "0123456789abcdef") != "" {
			return errors.New("incomplete validation or approval metadata")
		}
		expires := time.Unix(t.ExpiresAt, 0).UTC().Format("2006-01-02 15:04 MST")
		text += fmt.Sprintf("\n本地演练 · 版本页检查通过\nGit %s\nSHA-256 %s\n截止 %s", a.Commit, a.Digest, expires)
		if !g.multi && g.previewOrigin != "" {
			text += fmt.Sprintf("\n核对预览后操作 %s/v1/previews/%s/%s", g.previewOrigin, t.ID, a.ApprovalID)
			msg["link_preview_options"] = map[string]bool{"is_disabled": true}
		} else {
			text += "\n请在 Keymote 核对预览后操作。"
		}
		msg["reply_markup"] = map[string]any{"inline_keyboard": [][]map[string]string{{
			{"text": "批准演练", "callback_data": button("a", t.ID, a.ApprovalID)},
			{"text": "拒绝", "callback_data": button("r", t.ID, a.ApprovalID)},
		}}}
	}
	msg["text"] = text
	return g.telegram(ctx, "sendMessage", msg)
}

// A heartbeat never advances the cursor. Work is acknowledged only after delivery.
func (g *gateway) consume(ctx context.Context, stream io.Reader, cursor int64) error {
	sink := g.sink
	if sink == nil {
		sink = g
	}
	s := bufio.NewScanner(stream)
	s.Buffer(make([]byte, 4096), 1<<20)
	var body strings.Builder
	for s.Scan() {
		line := s.Text()
		if strings.HasPrefix(line, "data:") {
			if body.Len()+len(line) > 1<<20 {
				return errors.New("oversize event")
			}
			body.WriteString(strings.TrimPrefix(line, "data:"))
			body.WriteByte('\n')
		}
		if line != "" || body.Len() == 0 {
			continue
		}
		var e event
		if err := json.Unmarshal([]byte(body.String()), &e); err != nil {
			return err
		}
		body.Reset()
		if e.ID <= cursor {
			continue
		}
		call, cancel := context.WithTimeout(ctx, 12*time.Second)
		err := sink.deliver(call, e)
		cancel()
		if err != nil {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			c, readErr := g.readCheckpoint()
			if readErr != nil {
				return readErr
			}
			if c.FailedID != e.ID {
				c.Attempts = 0
			}
			c.FailedID, c.Reason, c.RetryAt = e.ID, "delivery_failed", 0
			c.Attempts++
			var retry retryAfter
			var status statusError
			if errors.As(err, &retry) {
				c.RetryAt = time.Now().Unix() + int64(retry)
				c.Reason = "rate_limited"
			} else if errors.As(err, &status) {
				c.Reason = fmt.Sprintf("http_%d", status)
			}
			if failure := g.save(c); failure != nil {
				return failure
			}
			return err
		}
		if err := g.save(checkpoint{Project: g.project, Chat: g.chat, Cursor: e.ID}); err != nil {
			return err
		}
		cursor = e.ID
	}
	if s.Err() != nil {
		return s.Err()
	}
	return io.EOF
}

func (g *gateway) subscribe(ctx context.Context, cursor int64) error {
	version := "v1"
	if g.multi {
		version = "v2"
		if _, err := g.routes(ctx); err != nil {
			return err
		}
	}
	req, err := http.NewRequestWithContext(ctx, "GET", fmt.Sprintf("%s/%s/events?after=%d", g.server, version, cursor), nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+g.token)
	req.Header.Set("Accept", "text/event-stream")
	resp, err := g.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 || !strings.HasPrefix(resp.Header.Get("Content-Type"), "text/event-stream") {
		return statusError(resp.StatusCode)
	}
	return g.consume(ctx, resp.Body, cursor)
}

func (g *gateway) follow(ctx context.Context) {
	backoff := time.Second
	for ctx.Err() == nil {
		state, err := g.readCheckpoint()
		cursor := state.Cursor
		if err == nil {
			if delay := time.Until(time.Unix(state.RetryAt, 0)); delay > 0 {
				select {
				case <-ctx.Done():
					return
				case <-time.After(min(delay, time.Hour)):
				}
			}
			stream, cancel := context.WithTimeout(ctx, 10*time.Minute)
			err = g.subscribe(stream, cursor)
			cancel()
		}
		if ctx.Err() != nil {
			return
		}
		if errors.Is(err, context.DeadlineExceeded) {
			backoff = time.Second
			continue
		}
		// Do not print network errors that can contain the Telegram bot URL.
		log.Printf("relay reconnecting, last cursor %d, failure type %T", cursor, err)
		delay := backoff
		var retry retryAfter
		if errors.As(err, &retry) {
			delay = time.Duration(retry) * time.Second
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}
		backoff = min(30*time.Second, backoff*2)
	}
}
