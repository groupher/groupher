defmodule GroupherServerWeb.Schema.CMS.Widgets do
  @moduledoc """
  Browser-session management of the community Widget installation.

      Dash frontend -> Widget management fields -> verified Lord session
  """
  use Helper.GqlSchemaSuite
  alias GroupherServerWeb.Resolvers.Widgets

  object :widget_appearance do
    field(:theme, non_null(:string))
    field(:wallpaper, non_null(:string))

    field(:accent_light, non_null(:string),
      resolve: fn value, _, _ -> {:ok, value.accentLight} end
    )

    field(:accent_dark, non_null(:string), resolve: fn value, _, _ -> {:ok, value.accentDark} end)
    field(:ink_light, non_null(:string), resolve: fn value, _, _ -> {:ok, value.inkLight} end)
    field(:ink_dark, non_null(:string), resolve: fn value, _, _ -> {:ok, value.inkDark} end)
  end

  object :widget_installation do
    field(:appearance, non_null(:widget_appearance))
    field(:public_id, non_null(:string))
    field(:allowed_origins, non_null(list_of(non_null(:string))))
    field(:enabled, non_null(:boolean))
  end

  object :widget_management_queries do
    field :widget_installation, :widget_installation do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&Widgets.settings/3)
    end
  end

  object :widget_management_mutations do
    field :save_widget_installation, non_null(:widget_installation) do
      arg(:community, non_null(:string))
      arg(:allowed_origins, non_null(list_of(non_null(:string))))
      arg(:enabled, non_null(:boolean))
      arg(:theme, :string)
      arg(:wallpaper, :string)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&Widgets.save/3)
    end

    field :rotate_widget_installation, non_null(:widget_installation) do
      arg(:community, non_null(:string))
      arg(:public_id, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&Widgets.rotate/3)
    end
  end
end
