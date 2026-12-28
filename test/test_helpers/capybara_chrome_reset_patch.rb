# Temporary: Chrome 158 rejects the "*" origin that Capybara 3.40.0 passes to
# Storage.clearDataForOrigin, so every system test errored in teardown with
# "invalid argument: * is not a valid URL". This is the merged but unreleased
# fix from https://github.com/teamcapybara/capybara/pull/2868.
#
# Delete this file, and its require in application_system_test_case.rb, once a
# Capybara release includes that change. The check below fails on any other
# version so the patch cannot outlive its reason unnoticed.
require "capybara/selenium/driver"
require "capybara/selenium/driver_specializations/chrome_driver"

unless Capybara::VERSION == "3.40.0"
  raise "Capybara is now #{Capybara::VERSION}. If it includes PR #2868, delete #{__FILE__}; otherwise update its version check."
end

module Capybara::Selenium::Driver::ChromeDriver
  def reset!
    # Use instance variable directly so we avoid starting the browser just to reset the session
    return unless @browser

    switch_to_window(window_handles.first)
    window_handles.slice(1..).each { |win| close_window(win) }
    return super if chromedriver_version < 73

    timer = Capybara::Helpers.timer(expire_in: 10)
    begin
      origin = current_origin
      clear_storage unless uniform_storage_clear?
      @browser.navigate.to("about:blank")
      wait_for_empty_page(timer)
    rescue *unhandled_alert_errors
      accept_unhandled_reset_alert
      retry
    end

    clear_browser_data(origin)
  end

  private
    def clear_browser_data(origin)
      execute_cdp("Storage.clearDataForOrigin", origin: "*", storageTypes: storage_types_to_clear)
    rescue Selenium::WebDriver::Error::InvalidArgumentError
      execute_cdp("Network.clearBrowserCookies")
      return unless origin && clear_all_storage?

      execute_cdp("Storage.clearDataForOrigin", origin: origin, storageTypes: "local_storage")
    end

    def current_origin
      origin = Addressable::URI.parse(current_url)&.origin
      origin if origin&.start_with?("http")
    end
end
