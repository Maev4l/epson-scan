// Package cmd holds the escan command-line interface.
package cmd

import (
	"errors"
	"fmt"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/knadh/koanf/parsers/yaml"
	"github.com/knadh/koanf/providers/env"
	"github.com/knadh/koanf/providers/file"
	"github.com/knadh/koanf/providers/posflag"
	"github.com/knadh/koanf/v2"
	"github.com/rs/zerolog"
	"github.com/rs/zerolog/log"
	"github.com/spf13/cobra"

	"github.com/maev4l/epson-scanner/packages/escan/internal/esci"
	"github.com/maev4l/epson-scanner/packages/escan/internal/transport"
)

// Config is the merged configuration: defaults < config file < ESCAN_* env < flags.
type Config struct {
	Host    string        `koanf:"host"`
	Timeout time.Duration `koanf:"timeout"`
	Verbose bool          `koanf:"verbose"`
	DPI     int           `koanf:"dpi"`
	Mode    string        `koanf:"mode"`
	Paper   string        `koanf:"paper"`
	Width   float64       `koanf:"width"`
	Height  float64       `koanf:"height"`
	Gamma   float64       `koanf:"gamma"`
	Quality int           `koanf:"quality"`
}

var rootCmd = &cobra.Command{
	Use:           "escan",
	Short:         "Scan from an Epson PX710W (Artisan 710) over Wi-Fi",
	SilenceUsage:  true,
	SilenceErrors: true,
}

func init() {
	pf := rootCmd.PersistentFlags()
	// The printer advertises itself over Bonjour under this name, so the
	// default works on a typical home network without any configuration.
	pf.String("host", "EPSONPX710W.local", "scanner hostname or IP (port 1865 is implied)")
	pf.Duration("timeout", 2*time.Minute, "timeout for each network exchange")
	pf.BoolP("verbose", "v", false, "debug logging")
	rootCmd.AddCommand(scanCmd, infoCmd)
}

// Execute runs the CLI.
func Execute() int {
	log.Logger = zerolog.New(zerolog.ConsoleWriter{Out: os.Stderr, TimeFormat: time.TimeOnly}).
		With().Timestamp().Logger().Level(zerolog.InfoLevel)
	if err := rootCmd.Execute(); err != nil {
		// A user-requested stop is not a failure; 130 is the shell convention
		// for "terminated by Ctrl-C", so scripts can tell the cases apart.
		if errors.Is(err, esci.ErrCancelled) {
			log.Warn().Msg("scan cancelled, nothing saved")
			return 130
		}
		log.Error().Err(err).Msg("escan failed")
		return 1
	}
	return 0
}

func loadConfig(cmd *cobra.Command) (Config, error) {
	k := koanf.New(".")
	if path, err := configPath(); err == nil {
		if err := k.Load(file.Provider(path), yaml.Parser()); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return Config{}, fmt.Errorf("read %s: %w", path, err)
		}
	}
	if err := k.Load(env.Provider("ESCAN_", ".", func(s string) string {
		return strings.ToLower(strings.TrimPrefix(s, "ESCAN_"))
	}), nil); err != nil {
		return Config{}, err
	}
	// posflag lets unset flags provide defaults without overriding values
	// that came from the config file or environment.
	if err := k.Load(posflag.Provider(cmd.Flags(), ".", k), nil); err != nil {
		return Config{}, err
	}
	var c Config
	if err := k.Unmarshal("", &c); err != nil {
		return Config{}, err
	}
	if c.Verbose {
		log.Logger = log.Logger.Level(zerolog.DebugLevel)
	}
	return c, nil
}

func configPath() (string, error) {
	if xdg := os.Getenv("XDG_CONFIG_HOME"); xdg != "" {
		return filepath.Join(xdg, "escan", "config.yaml"), nil
	}
	// ~/.config rather than os.UserConfigDir (~/Library/Application Support
	// on macOS): command-line users expect dotfile-style settings there.
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".config", "escan", "config.yaml"), nil
}

func dial(c Config) (*transport.Conn, error) {
	addr := net.JoinHostPort(c.Host, strconv.Itoa(transport.DefaultPort))
	log.Debug().Str("addr", addr).Msg("connecting")
	return transport.Dial(addr, c.Timeout)
}
