defmodule ChathamsWeb.Router do
  use ChathamsWeb, :router

  import Blank.Router
  import Blank.Plugs.Auth, only: [fetch_current_user: 2, require_authenticated_user: 2]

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

  # ponytail: Blank has no router block yet for signed-in pages that are not
  # admin pages (TomGrozev/blank#38 feature 2), so this composes Blank's public
  # auth plugs and on_mount hooks. Swap for Blank's block when it lands.
  pipeline :signed_in do
    plug :fetch_current_user
    plug :require_authenticated_user
  end

  scope "/", ChathamsWeb do
    pipe_through [:browser, :signed_in]

    live_session :staff_portal,
      on_mount: [{Blank.Plugs.Auth, :ensure_authenticated}, {ChathamsWeb.StaffAuth, :staff}] do
      live "/", Portal.BalanceLive, :index
      live "/history", Portal.HistoryLive, :index
      live "/statement", Portal.StatementLive, :index
      live "/claims", Portal.ClaimsLive, :index
      live "/prices", Portal.PriceListLive, :index
    end

    live_session :not_staff,
      on_mount: [{Blank.Plugs.Auth, :ensure_authenticated}, {ChathamsWeb.StaffAuth, :not_staff}] do
      live "/not-staff", Portal.NotStaffLive, :index
    end
  end

  # Blank's admin session runs these hooks before its own, so the gate signs
  # the person in first. It keeps staff off every admin LiveView, Blank's own
  # pages included.
  blank_admin "/admin",
    on_mount: [
      {Blank.Plugs.Auth, :ensure_authenticated},
      {ChathamsWeb.StaffAuth, :admin},
      {ChathamsWeb.StaffAuth, :admin_home}
    ] do
    live "/home", ChathamsWeb.Admin.HomeLive, :home
    live "/reports/:report", ChathamsWeb.Admin.ReportLive, :show
    get "/reports/:report/csv", ChathamsWeb.Admin.ReportsController, :download
    live "/statements/:sid", ChathamsWeb.Admin.StatementLive, :show
    live "/directory", ChathamsWeb.Admin.DirectoryLive, :index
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
