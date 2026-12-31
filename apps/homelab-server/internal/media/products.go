package media

import (
	"context"
	"sync/atomic"
)

// Products holds the adapters in use. Each addon adds its own when it is mounted.
// Tests mount an addon again to swap its service while requests are running.
type Products struct {
	downloads atomic.Pointer[Downloads]
	library   atomic.Pointer[Library]
	signIn    atomic.Pointer[SignIn]
}

func (p *Products) UseDownloads(client DownloadClient) { p.downloads.Store(&Downloads{client}) }
func (p *Products) UseLibrary(library Library)         { p.library.Store(&library) }
func (p *Products) UseSignIn(signIn SignIn)            { p.signIn.Store(&signIn) }

// Downloads is nil when no download client is enabled.
func (p *Products) Downloads() *Downloads { return p.downloads.Load() }

// Library is nil when no library is enabled.
func (p *Products) Library() Library { return load(&p.library) }

// SignIn is nil when no product needs one.
func (p *Products) SignIn() SignIn { return load(&p.signIn) }

// Watched is empty without a library or a grant to it.
func (p *Products) Watched(ctx context.Context, access LibraryAccess) []TitleID {
	library := p.Library()
	if library == nil || access.Token == "" {
		return nil
	}
	return library.Watched(ctx, access)
}

func load[Port any](slot *atomic.Pointer[Port]) Port {
	if port := slot.Load(); port != nil {
		return *port
	}
	var none Port
	return none
}
