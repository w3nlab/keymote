package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"
)

const projectID = "11111111111111111111111111111111"
const teamID = "22222222222222222222222222222222"

func TestProjectDeliveryResumesAfterPartialFailure(t *testing.T) {
	sends := map[int64]int{}
	attempts := 0
	version := int64(9)
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/v2/channels":
			rows := []channelBinding{}
			for _, topic := range []int64{12, 24} {
				rows = append(rows, channelBinding{deliveryTarget: deliveryTarget{-100, topic, version}, ProjectID: projectID, TeamID: teamID, Users: []string{"42"}})
			}
			data, _ := json.Marshal(routeCatalog{ServerID: taskID, Bindings: rows})
			return response(200, string(data)), nil
		case "/v2/projects/" + projectID + "/tasks/" + taskID:
			if r.Header.Get("X-Telegram-Chat") != "-100" || r.Header.Get("X-Telegram-Binding") != "9" {
				t.Error("missing scope")
			}
			data, _ := json.Marshal(task{ID: taskID, ProjectID: projectID, TeamID: teamID, Project: "Shop", TeamName: "Ops", Status: "succeeded"})
			return response(200, string(data)), nil
		case "/sendMessage":
			var msg struct {
				Topic int64 `json:"message_thread_id"`
			}
			if err := json.NewDecoder(r.Body).Decode(&msg); err != nil {
				return nil, err
			}
			sends[msg.Topic]++
			if msg.Topic == 24 {
				attempts++
				if attempts == 1 {
					return response(429, `{"ok":false,"parameters":{"retry_after":1}}`), nil
				}
			}
			return response(200, `{"ok":true}`), nil
		}
		return nil, fmt.Errorf("unexpected call")
	})
	g.multi = true
	ctx := context.Background()
	if err := g.pinServer(ctx); err != nil {
		t.Fatal(err)
	}
	e := event{ID: 20, Version: 2, ProjectID: projectID, TeamID: teamID, TaskID: taskID, Status: "succeeded",
		Targets: []deliveryTarget{{-100, 12, 9}, {-100, 24, 9}, {-200, 99, 1}}}
	e.Event.Type = "RUN_FINISHED"
	stream := func(cursor int64) error {
		data, _ := json.Marshal(e)
		return g.consume(ctx, strings.NewReader("data: "+string(data)+"\n\n"), cursor)
	}
	if err := stream(0); err != retryAfter(1) {
		t.Fatal(err)
	}
	c, err := g.readCheckpoint()
	if err != nil || c.Cursor != 0 || len(c.Delivered) != 1 || c.PartialID != 20 {
		t.Fatal("lost first destination", c, err)
	}
	if err := stream(0); err != io.EOF {
		t.Fatal(err)
	}
	if cursor, err := g.load(); err != nil || cursor != 20 {
		t.Fatal(cursor, err)
	}
	version++
	e.ID = 21
	if err := stream(20); err != io.EOF {
		t.Fatal(err)
	}
	if len(sends) != 2 || sends[12] != 1 || sends[24] != 2 {
		t.Fatal("duplicate or stale target", sends)
	}
	g.serverID = teamID
	if _, err := g.routes(ctx); err == nil {
		t.Fatal("identity substitution")
	}
}

func TestProjectLoopback(t *testing.T) {
	server := os.Getenv("KEYMOTE_PROJECT_GATEWAY_URL")
	if !strings.HasPrefix(server, "http://127.0.0.1:") {
		t.Skip("run via make smoke-project-telegram")
	}
	release := os.Getenv("KEYMOTE_PROJECT_APPROVAL_TASK")
	ctx, cancel := context.WithTimeout(context.Background(), 55*time.Second)
	defer cancel()
	type card struct {
		Chat   int64 `json:"chat_id"`
		Topic  int64 `json:"message_thread_id"`
		Text   string
		Markup struct {
			Keys [][]map[string]string `json:"inline_keyboard"`
		} `json:"reply_markup"`
	}
	cards := make(chan card, 40)
	answers := make(chan string, 8)
	g := setup(t, func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != "fake-bot" {
			if "http://"+r.URL.Host != server {
				return nil, fmt.Errorf("non-loopback request")
			}
			return http.DefaultTransport.RoundTrip(r)
		}
		var msg card
		if err := json.NewDecoder(r.Body).Decode(&msg); err != nil {
			return nil, err
		}
		if r.URL.Path == "/answerCallbackQuery" {
			answers <- msg.Text
		} else {
			cards <- msg
		}
		return response(200, `{"ok":true}`), nil
	})
	g.multi = true
	g.token = os.Getenv("KEYMOTE_PROJECT_GATEWAY_TOKEN")
	g.server = server
	g.users[43] = true
	if err := g.pinServer(ctx); err != nil {
		t.Fatal(err)
	}
	ended := make(chan error, 1)
	go func() { ended <- g.subscribe(ctx, 0) }()
	defer func() { cancel(); <-ended }()
	for _, topic := range []int64{18, 24, 24} {
		m := incoming()
		m.Topic = topic
		m.Text = "@team_bot 转给 Shop 项目处理。私有正文"
		if send(g, update{Message: m}, g.secret) != 200 {
			t.Fatal("submission failed")
		}
	}
	done := map[int64]bool{}
	var buttonData string
	for len(done) < 2 {
		select {
		case <-ctx.Done():
			t.Fatal("expected both project receipts", done)
		case err := <-ended:
			ended <- err
			t.Fatal("subscription ended", err)
		case msg := <-cards:
			if msg.Chat != -100 || (msg.Topic != 12 && msg.Topic != 24) || strings.Contains(msg.Text, "私有正文") ||
				(msg.Topic == 12) != strings.HasPrefix(msg.Text, "Shop / Shop Team") ||
				(msg.Topic == 24) != strings.HasPrefix(msg.Text, "Brand / Brand Team") {
				t.Fatal("incorrect disclosure", msg)
			}
			if len(msg.Markup.Keys) > 0 {
				if msg.Topic != 12 || !strings.Contains(msg.Text, release[:8]) {
					t.Fatal("wrong approval card")
				}
				buttonData = msg.Markup.Keys[0][0]["callback_data"]
				q := callback{ID: "fixture", From: user{ID: 43}, Message: *incoming(), Data: buttonData}
				q.Message.From = user{ID: 123, Bot: true}
				if send(g, update{Callback: &q}, g.secret) != 200 || len(answers) != 0 {
					t.Fatal("non-approver")
				}
				q.From.ID = 42
				q.Message.Topic = 24
				if send(g, update{Callback: &q}, g.secret) != 200 || len(answers) != 1 || !strings.Contains(<-answers, "失效") {
					t.Fatal("cross-topic approval")
				}
				q.Message.Topic = 12
				if send(g, update{Callback: &q}, g.secret) != 200 || len(answers) != 1 || !strings.Contains(<-answers, "已记录") {
					t.Fatal("missing approval")
				}
			}
			if strings.Contains(msg.Text, "已完成") {
				done[msg.Topic] = true
			}
		}
	}
	if buttonData == "" {
		t.Fatal("no release approval")
	}
	query := incoming()
	query.Text = "@team_bot 进度 #" + release[:8]
	query.Topic = 24
	if send(g, update{Message: query}, g.secret) != 200 || len(cards) != 1 || !strings.Contains((<-cards).Text, "没有唯一") {
		t.Fatal("cross-topic lookup")
	}
	query.Topic = 12
	if send(g, update{Message: query}, g.secret) != 200 || len(cards) != 1 || !strings.Contains((<-cards).Text, "Shop / Shop Team") {
		t.Fatal("lookup failed")
	}
	t.Log("2 project topics, independent progress, callback eligibility, one approval, cross-topic lookup filtered")
}
