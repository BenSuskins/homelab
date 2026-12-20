package seerr

import (
	"encoding/json"
	"testing"
)

func TestSeasonPackProgress(test *testing.T) {
	var item mediaRequest
	err := json.Unmarshal([]byte(`{"status":2,"is4k":true,"seasons":[{"seasonNumber":2}],
        "media":{"status":5,"status4k":3,"downloadStatus":[{"status":"failed"}],"downloadStatus4k":[
        {"episode":{"seasonNumber":1},"status":"failed"},
        {"episode":{"seasonNumber":2},"downloadId":"pack","status":"downloading","size":100,"sizeLeft":75,"timeLeft":"01:02:03"},
        {"episode":{"seasonNumber":2},"downloadId":"pack","status":"downloading","size":100,"sizeLeft":75}]}}`), &item)
	if err != nil {
		test.Fatal(err)
	}
	if item.prepare() != "downloading" || item.Transfer == nil || item.Transfer.Fraction == nil ||
		*item.Transfer.Fraction != 0.25 || item.Transfer.Remaining != "01:02:03" {
		test.Fatalf("wrong transfer %+v", item.Transfer)
	}
	if item.Media.DownloadStatus != nil || item.Media.DownloadStatus4K != nil {
		test.Fatal("raw queue exposed")
	}
}

func TestInvalidProgress(test *testing.T) {
	total, left := 100.0, 120.0
	result := progress([]queueItem{{Status: "downloading", Size: &total, SizeLeft: &left, TimeLeft: "unknown"}})
	if result.Stage != "Downloading" || result.Fraction != nil || result.Remaining != "" {
		test.Fatalf("%+v", result)
	}
}
