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
    field(:capture_environment, non_null(:boolean))
    field(:url_query_allowlist, non_null(list_of(non_null(:string))))
    field(:site_name, :string)
    field(:appearance, non_null(:widget_appearance))
    field(:public_id, non_null(:string))
    field(:allowed_origins, non_null(list_of(non_null(:string))))
    field(:enabled, non_null(:boolean))
  end

  enum :widget_item_type do
    value(:annotation)
    value(:attachment)
  end

  object :widget_moderation_item do
    field(:submission_id, non_null(:id))
    field(:item_type, non_null(:widget_item_type))
    field(:item_key, non_null(:id))
    field(:label, non_null(:string))
    field(:removed, non_null(:boolean))
  end

  input_object :widget_editor_target do
    field(:article, non_null(:article_path_input))
    field(:working_copy_id, :id)
    field(:comment_inner_id, :id)
  end

  input_object :annotation_region_input do
    field(:x, non_null(:float))
    field(:y, non_null(:float))
    field(:width, non_null(:float))
    field(:height, non_null(:float))
  end

  object :widget_item_upload do
    field(:upload_ref, non_null(:string))
    field(:asset_public_ref, non_null(:string))
    field(:capability, non_null(:string))
    field(:endpoint, non_null(:string))
  end

  input_object :widget_item_edit_input do
    field(:id, non_null(:id))
    field(:item_type, non_null(:widget_item_type))
    field(:remove, :boolean)
    field(:region, :annotation_region_input)
    field(:upload_ref, :string)
    field(:thumbnail_upload_ref, :string)
  end

  object :widget_editor_item do
    field(:id, non_null(:id))
    field(:item_type, non_null(:widget_item_type))
    field(:label, non_null(:string))
    field(:region, :json)
  end

  object :widget_management_queries do
    field :widget_editor_items, non_null(list_of(non_null(:widget_editor_item))) do
      arg(:target, non_null(:widget_editor_target))
      middleware(M.Authorize, :login)
      resolve(&Widgets.editor_items/3)
    end

    field :widget_installation, :widget_installation do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&Widgets.settings/3)
    end
  end

  object :widget_management_mutations do
    field :create_widget_edit_upload, :widget_item_upload do
      arg(:target, non_null(:widget_editor_target))
      arg(:item_type, non_null(:widget_item_type))
      arg(:id, non_null(:id))
      arg(:command_id, non_null(:id))
      arg(:file, non_null(:community_asset_upload_file_input))
      middleware(M.Authorize, :login)
      resolve(&Widgets.edit_upload/3)
    end

    field :moderate_widget_item, non_null(:id) do
      arg(:article, non_null(:article_path_input))
      arg(:submission_id, non_null(:id))
      arg(:item_type, non_null(:widget_item_type))
      arg(:item_key, non_null(:id))
      arg(:removed, non_null(:boolean))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&Widgets.moderate_item/3)
    end

    field :save_widget_installation, non_null(:widget_installation) do
      arg(:community, non_null(:string))
      arg(:allowed_origins, non_null(list_of(non_null(:string))))
      arg(:enabled, non_null(:boolean))
      arg(:capture_environment, :boolean)
      arg(:url_query_allowlist, list_of(non_null(:string)))
      arg(:site_name, :string)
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
