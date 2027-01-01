defmodule ChathamsWeb.Router do
  use ChathamsWeb, :router

  import Blank.Router

  # The root layouts run an inline theme <script> before the bundle loads. A
  # per-request nonce would break it until the layout takes a nonce assign, so
  # the policy allows inline script for now.
  # ponytail: 'unsafe-inline' in script-src allows the inline theme script;
  # upgrade path is a nonce generated per request and passed to the layout.
  # Sobelow reads this attribute, so it must stay a literal map with a literal
  # header value; do not build it with a module attribute computation.
  @content_security_policy %{
    "content-security-policy" =>
      "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'; connect-src 'self' ws: wss:"
  }

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ChathamsWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, @content_security_policy
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  blank_auth("/auth")

  blank_authenticated "/",
    live_session_name: :staff_portal,
    on_mount: [
      {Blank.Plugs.Auth, :ensure_authenticated},
      {ChathamsWeb.StaffAuth, :staff}
    ] do
    live "/", ChathamsWeb.Portal.BalanceLive, :index
    live "/history", ChathamsWeb.Portal.HistoryLive, :index
    live "/statement", ChathamsWeb.Portal.StatementLive, :index
    live "/claims", ChathamsWeb.Portal.ClaimsLive, :index
    live "/prices", ChathamsWeb.Portal.PriceListLive, :index
  end

  blank_authenticated "/not-staff",
    live_session_name: :not_staff,
    on_mount: [
      {Blank.Plugs.Auth, :ensure_authenticated},
      {ChathamsWeb.StaffAuth, :not_staff}
    ] do
    live "/", ChathamsWeb.Portal.NotStaffLive, :index
  end

  # Blank prepends custom hooks before its own auth hooks, so each scope names
  # ensure_authenticated first. StaffAuth then runs with current_user set.
  blank_admin "/admin",
    on_mount: [
      {Blank.Plugs.Auth, :ensure_authenticated},
      {ChathamsWeb.StaffAuth, :admin_home}
    ] do
    live "/home", ChathamsWeb.Admin.HomeLive, :home
    live "/reports/:report", ChathamsWeb.Admin.ReportLive, :show
    get "/reports/:report/csv", ChathamsWeb.Admin.ReportsController, :download
    live "/statements/:sid", ChathamsWeb.Admin.StatementLive, :show
    live "/directory", ChathamsWeb.Admin.DirectoryLive, :index
    live "/staff-csv", ChathamsWeb.Admin.StaffCsvLive, :index
    admin_page("/staff", ChathamsWeb.Admin.StaffLive)
    admin_page("/settings/chathams", ChathamsWeb.Admin.SettingsLive)
    live "/sheets/print", ChathamsWeb.Admin.SheetPrintLive, :index
    live "/scans", ChathamsWeb.Admin.ScanLive, :index
    live "/scans/:id", ChathamsWeb.Admin.ScanLive, :show
    live "/scans/:id/review", ChathamsWeb.Admin.ScanReviewLive, :review
    live "/scans/:id/corrections", ChathamsWeb.Admin.CorrectionsLive, :show
    admin_page("/payments", ChathamsWeb.Admin.PaymentsLive)
    admin_page("/payment-claims", ChathamsWeb.Admin.PaymentClaimsLive)
    admin_page("/adjustments", ChathamsWeb.Admin.AdjustmentsLive)
    admin_page("/cash-counts", ChathamsWeb.Admin.CashCountsLive)
    admin_page("/products", ChathamsWeb.Admin.ProductsLive)

    live("/poster", ChathamsWeb.Admin.PosterLive, :poster)
  end

  # Other scopes may use custom stacks.
  # scope "/api", ChathamsWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:chathams, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: ChathamsWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
