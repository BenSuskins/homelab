package servarr

import (
	"context"
	"net/http"
	"net/url"
	"slices"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
)

// Releases asks every indexer, which can take over a minute. The product puts the best first.
func (c Client) Releases(ctx context.Context, query url.Values) ([]media.Release, error) {
	var found []struct {
		GUID, Title, Indexer string
		IndexerID, Age       int
		Size                 int64
		Seeders              *int
		Rejections           []string
		DownloadAllowed      bool
		Quality              struct{ Quality struct{ Name string } }
	}
	if err := c.Get(upstream.Patiently(ctx), "release", query, &found); err != nil {
		return nil, err
	}
	releases := make([]media.Release, 0, len(found))
	for _, release := range found {
		releases = append(releases, media.Release{
			ID: release.GUID, Indexer: release.IndexerID, Name: release.Title, Source: release.Indexer,
			Quality: release.Quality.Quality.Name, Bytes: release.Size, Days: release.Age, Seeders: release.Seeders,
			Rejections: release.Rejections, Downloadable: release.DownloadAllowed,
		})
	}
	return releases, nil
}

func (c Client) Grab(ctx context.Context, release media.Release) error {
	return c.Post(upstream.Patiently(ctx), "release", struct {
		GUID    string `json:"guid"`
		Indexer int    `json:"indexerId"`
	}{release.ID, release.Indexer}, nil)
}

// Download is one release in the queue. Sonarr lists a release once for each episode in it.
type Download struct {
	media.Delivery
	Movie, Series int
	Season        *int
	Episodes      []int
}

// Queue returns the downloads that match the query, or all of them.
func (c Client) Queue(ctx context.Context, query url.Values) ([]Download, error) {
	var entries []struct {
		ID, MovieID, SeriesID, EpisodeID int
		SeasonNumber                     *int
		Title, DownloadID, ErrorMessage  string
		Size, SizeLeft                   float64
		StatusMessages                   []struct{ Messages []string }
	}
	if err := c.Get(ctx, "queue/details", query, &entries); err != nil {
		return nil, err
	}
	downloads := []Download{}
	seen := map[string]int{}
	for _, entry := range entries {
		index, known := seen[entry.DownloadID]
		if !known || entry.DownloadID == "" {
			index = len(downloads)
			seen[entry.DownloadID] = index
			download := Download{
				Delivery: media.Delivery{ID: entry.ID, Release: entry.Title},
				Movie:    entry.MovieID, Series: entry.SeriesID, Season: entry.SeasonNumber,
			}
			if entry.Size > 0 && entry.SizeLeft >= 0 && entry.SizeLeft <= entry.Size {
				progress := 1 - entry.SizeLeft/entry.Size
				download.Progress = &progress
			}
			download.explain(entry.ErrorMessage)
			for _, status := range entry.StatusMessages {
				download.explain(status.Messages...)
			}
			downloads = append(downloads, download)
		}
		if entry.EpisodeID != 0 {
			downloads[index].Episodes = append(downloads[index].Episodes, entry.EpisodeID)
		}
	}
	return downloads, nil
}

func (d *Download) explain(problems ...string) {
	for _, problem := range problems {
		if problem != "" && !slices.Contains(d.Problems, problem) {
			d.Problems = append(d.Problems, problem)
		}
	}
}

func (c Client) Deliveries(ctx context.Context, query url.Values) ([]media.Delivery, error) {
	downloads, err := c.Queue(ctx, query)
	if err != nil {
		return nil, err
	}
	deliveries := make([]media.Delivery, 0, len(downloads))
	for _, download := range downloads {
		deliveries = append(deliveries, download.Delivery)
	}
	return deliveries, nil
}

// Replace blocks a download for good, deletes its files, and starts the search that next describes.
// The product could search by itself, but only if its settings allow that.
func (c Client) Replace(ctx context.Context, delivery int, next func(Download) any) (int, error) {
	downloads, err := c.Queue(ctx, nil)
	if err != nil {
		return 0, err
	}
	for _, download := range downloads {
		if download.ID != delivery {
			continue
		}
		query := url.Values{"removeFromClient": {"true"}, "blocklist": {"true"}, "skipRedownload": {"true"}}
		path := "queue/" + strconv.Itoa(delivery) + "?" + query.Encode()
		if err := c.call(ctx, http.MethodDelete, path, nil, nil); err != nil {
			return 0, err
		}
		search, err := c.Start(ctx, next(download))
		if err != nil {
			return 0, media.Refusal{
				Reason: err, Message: "The release is blocked, but the new search did not start. Search again.",
			}
		}
		return search, nil
	}
	return 0, media.ErrChanged
}
