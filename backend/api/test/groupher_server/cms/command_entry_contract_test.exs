defmodule GroupherServer.Test.CMS.CommandEntryContractTest do
  use ExUnit.Case, async: true

  alias GroupherServer.CMS

  test "legacy error delegates are absent while the underlying error contracts remain" do
    Code.ensure_loaded!(CMS)

    for {name, arity} <- [
          error_cat_custom: 0,
          error_cat_custom: 1,
          error_cat_invalid_requirement: 0,
          error_cat_invalid_requirement: 1,
          error_cat_missing_passport: 0,
          error_cat_missing_passport: 1,
          unsupported_community_trash_thread_error: 0
        ] do
      refute function_exported?(CMS, name, arity)
    end

    assert %{code: 4001, details: nil} = CMS.ErrorCat.custom()
    assert %{code: 4001, details: "details"} = CMS.ErrorCat.custom("details")
    assert %{code: 4502, details: nil} = CMS.ErrorCat.invalid_requirement()
    assert %{code: 4502, details: "details"} = CMS.ErrorCat.invalid_requirement("details")
    assert %{code: 4505, details: nil} = CMS.ErrorCat.missing_passport()
    assert %{code: 4505, details: "details"} = CMS.ErrorCat.missing_passport("details")
    assert %{code: 6033} = CMS.Articles.ErrorCat.unsupported_community_trash_thread()
  end

  test "public write entries require actor and command identity in their signatures" do
    Code.ensure_loaded!(CMS)

    for {name, rejected_arities, retained_arity} <- [
          {:create_community, [2], 3},
          {:update_community, [3], 4},
          {:create_community_category, [2], 3},
          {:tag_article, [2, 3], 4},
          {:untag_article, [2, 3], 4},
          {:create_community_tag, [4], 5},
          {:create_community_tag_group, [3, 4], 5},
          {:update_community_tag_group, [4, 5], 6},
          {:delete_community_tag_group, [3, 4], 5},
          {:register_community_asset, [3], 4},
          {:save_custom_theme_preset, [2, 3], 4},
          {:select_theme_preset, [2, 3], 4}
        ] do
      for arity <- rejected_arities do
        refute function_exported?(CMS, name, arity), "unexpected #{name}/#{arity}"
      end

      assert function_exported?(CMS, name, retained_arity), "missing #{name}/#{retained_arity}"
    end

    refute function_exported?(CMS, :get_marker_field, 2)
    Code.ensure_loaded!(CMS.Assets)
    refute function_exported?(CMS.Assets, :register_to_community, 3)
    refute function_exported?(CMS.Assets, :register, 3)
    refute function_exported?(CMS.Assets, :register, 4)
    assert function_exported?(CMS.Assets, :register_to_community, 4)
  end

  test "shared arities retain their valid commands" do
    Code.ensure_loaded!(CMS.Comments)
    Code.ensure_loaded!(CMS.Dashboard)
    Code.ensure_loaded!(CMS.Comments.Commands.StateChange)

    assert function_exported?(CMS.Comments, :create_comment, 5)
    assert function_exported?(CMS.Dashboard, :update, 4)
    assert function_exported?(CMS.Comments.Commands.StateChange, :execute, 3)
  end
end
