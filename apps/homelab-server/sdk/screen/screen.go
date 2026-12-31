// Package screen describes controls that the app draws exactly as the server sends them.
package screen

// Action is a button. The app posts to Path, or shows Confirm first when it is set.
type Action struct {
	Label       string `json:"label"`
	Symbol      string `json:"symbol,omitempty"`
	Destructive bool   `json:"destructive,omitempty"`
	Disabled    bool   `json:"disabled,omitempty"`
	// Path is relative to /v1.
	Path    string   `json:"path,omitempty"`
	Confirm *Confirm `json:"confirm,omitempty"`
	// Authorize asks for Face ID or the passcode first, and gives the reason to show.
	Authorize string `json:"authorize,omitempty"`
	// Spoken replaces the label for people who use VoiceOver.
	Spoken string `json:"spoken,omitempty"`
}

// Confirm asks before acting. The app adds its own Cancel button.
type Confirm struct {
	Title   string   `json:"title"`
	Message string   `json:"message"`
	Actions []Action `json:"actions"`
}

// Toggle is a switch. The app posts to Path to flip it.
type Toggle struct {
	Label  string `json:"label"`
	Symbol string `json:"symbol"`
	Detail string `json:"detail"`
	On     bool   `json:"on"`
	Path   string `json:"path"`
}

// NumberField edits a whole number from 0 to Maximum. The app posts {"value": n} to Path.
type NumberField struct {
	Label   string `json:"label"`
	Value   string `json:"value"`
	Title   string `json:"title"`
	Heading string `json:"heading"`
	Detail  string `json:"detail"`
	Prompt  string `json:"prompt"`
	Unit    string `json:"unit"`
	Note    string `json:"note"`
	Invalid string `json:"invalid"`
	Maximum int    `json:"maximum"`
	Path    string `json:"path"`
}

// Link opens a page outside the app.
type Link struct {
	Label  string `json:"label"`
	Symbol string `json:"symbol"`
	URL    string `json:"url"`
}

// Empty fills a list that has no rows.
type Empty struct {
	Title   string `json:"title"`
	Message string `json:"message"`
	Symbol  string `json:"symbol"`
}

// Failure explains a request that did not work.
type Failure struct {
	// SignIn means that the person has to sign in to the product again.
	SignIn  bool   `json:"signIn,omitempty"`
	Message string `json:"message"`
}

// Notice tells the person something after an action that worked.
type Notice struct {
	Message string `json:"message"`
}

// Progress reports on work that takes a while. The app shows Message, and loads Next for a
// newer Progress after Wait seconds. Without Next, the work has ended.
type Progress struct {
	Message string `json:"message"`
	Tone    string `json:"tone,omitempty"`
	Next    string `json:"next,omitempty"`
	Wait    int    `json:"wait,omitempty"`
}

// Filter narrows a list. The app sends the chosen value back as the query parameter Name.
type Filter struct {
	Name     string   `json:"name"`
	Label    string   `json:"label"`
	Selected string   `json:"selected"`
	Options  []Option `json:"options"`
	// Menu suits long lists of options. The app shows short ones side by side.
	Menu bool `json:"menu,omitempty"`
}

type Option struct {
	Value string `json:"value"`
	Label string `json:"label"`
	// Spoken replaces a short label for people who use VoiceOver.
	Spoken string `json:"spoken,omitempty"`
}

// Tile shows one reading. Tone names its subject. Alert replaces it when the reading needs attention.
type Tile struct {
	Title  string `json:"title"`
	Value  string `json:"value"`
	Symbol string `json:"symbol"`
	Tone   string `json:"tone"`
	Alert  string `json:"alert,omitempty"`
	Trend  *Trend `json:"trend,omitempty"`
}

// Trend is a small chart, oldest point first. Empty replaces it when there are too few points.
type Trend struct {
	Points []Point `json:"points"`
	Empty  string  `json:"empty"`
}

// Point is a reading at a time in Unix seconds.
type Point struct {
	Date  float64 `json:"date"`
	Value float64 `json:"value"`
}

// Status is a word for how something is, with the tone to draw it in.
type Status struct {
	Label string `json:"label"`
	Tone  string `json:"tone"`
}
