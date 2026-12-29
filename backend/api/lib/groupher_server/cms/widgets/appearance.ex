defmodule GroupherServer.CMS.Widgets.Appearance do
  @moduledoc """
  Projects the saved Widget appearance and the community's current theme colors.

      Widget installation -> community layout preset -> public appearance
  """

  alias GroupherServer.{CMS, Repo}
  alias CMS.Dashboard.ThemePreset

  @wallpapers ~w(none amber-mauve sky-mauve-blue stone-green)

  def validate(theme, wallpaper) do
    if theme in ~w(system light dark) and wallpaper in @wallpapers do
      {:ok, %{theme: theme, wallpaper: wallpaper}}
    else
      {:error, "Invalid Widget appearance."}
    end
  end

  def project(installation, community) do
    dashboard = Repo.preload(community, :dashboard).dashboard
    layout = dashboard && dashboard.layout

    colors =
      ThemePreset.resolve(layout && layout.theme_preset, layout && layout.custom_theme_preset)

    light = expanded_hex(get_in(colors, ["light", "primaryColor"]))
    dark = expanded_hex(get_in(colors, ["dark", "primaryColor"]))

    %{
      theme: installation.theme,
      wallpaper: installation.wallpaper,
      accentLight: light,
      accentDark: dark,
      inkLight: foreground(light),
      inkDark: foreground(dark)
    }
  end

  defp expanded_hex(<<"#", r, g, b>>), do: <<"#", r, r, g, g, b, b>>
  defp expanded_hex(<<"#", _::binary-size(6)>> = color), do: color
  defp expanded_hex(_), do: "#333333"

  defp foreground("#" <> rgb) do
    [red, green, blue] =
      for <<component::8 <- Base.decode16!(rgb, case: :mixed)>> do
        value = component / 255
        if value <= 0.04045, do: value / 12.92, else: :math.pow((value + 0.055) / 1.055, 2.4)
      end

    luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722
    if luminance > 0.179, do: "#000000", else: "#ffffff"
  end
end
