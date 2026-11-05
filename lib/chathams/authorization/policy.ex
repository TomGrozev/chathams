defmodule Chathams.Authorization.Policy do
  @moduledoc """
  The app's Blank authorization policy.

  Admin pages are gated one page at a time: each admin LiveView declares its
  own resource type and Blank asks `Blank.Authorization.can?/3` for it. The
  admin role is one role for the whole admin panel (the spec's "Admin is a
  Blank role named `admin`"), so one role decision covers every resource type
  those pages declare.

  Blank handles `:system_admin` before this module is asked. Everyone without
  the admin role is denied.
  """

  use Blank.Authorization.Policy

  alias Blank.Accounts.User

  @admin_role :admin

  @doc """
  True when the user holds the admin role, false for every other user.
  """
  @impl Blank.Authorization.Policy
  @spec policy(User.t() | term(), term(), Blank.Scope.t()) :: boolean()
  def policy(%User{roles: roles}, _action, _scope), do: @admin_role in roles
  def policy(_user, _action, _scope), do: false
end
