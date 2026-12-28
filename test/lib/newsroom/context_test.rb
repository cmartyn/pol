require "test_helper"

class Newsroom::ContextTest < ActiveSupport::TestCase
  test "prior headlines citing an excluded firm cannot serve as evidence for new coverage" do
    pollsters(:beacon_polling).update!(excluded: true, exclusion_reason: "Withdrawn")
    payload = Newsroom::Context.daily_brief(model_run: @run)
    headline = payload[:recent_headlines].sole
    assert headline[:excluded_source]
    assert_includes headline[:headline], Newsroom::Context::EXCLUDED_SOURCE_MARKER
    assert_not_includes payload[:citable_poll_ids], polls(:maine_poll_one).id
  end

  test "prior headlines with superseded baselines cannot support new forecast claims" do
    corrected = ModelRun.create!(status: :succeeded, trigger: :manual, started_at: Time.current,
      params_snapshot: { house_baselines: { revision: Forecast::HouseBaselines.current.revision } })
    payload = Newsroom::Context.daily_brief(model_run: corrected)
    headline = payload[:recent_headlines].sole
    assert headline[:superseded_baseline]
    assert_includes headline[:headline], Newsroom::Context::SUPERSEDED_BASELINE_MARKER
  end

  # Everything the model is told comes from these rows and nowhere else, so
  # these tests are the ones that decide what it is possible for a dispatch to
  # say. They run entirely off fixtures; no request leaves the process.
  setup do
    @race = races(:senate_maine)
    @run = model_runs(:model_run_one)
    @polls = [ polls(:maine_poll_one), polls(:maine_poll_two) ]
  end

  test "a poll reaction payload carries the race, its candidates and the current forecast" do
    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

    assert_equal "poll_reaction", payload[:kind]
    assert_equal "Maine Senate", payload.dig(:race, :name)
    assert_equal "Maine", payload.dig(:race, :state)
    assert_equal({ name: "Pat Rivers", party: "Republican" }, payload.dig(:race, :incumbent))
    assert_includes payload.dig(:race, :candidates), { name: "Jordan Ellis", party: "Democrat", incumbent: false }

    forecast = payload.dig(:race, :forecast)
    assert_equal "62%", forecast[:dem_win]
    assert_equal "38%", forecast[:rep_win]
    assert_equal "62 in 100", forecast[:dem_win_in_100]
    assert_equal "D+3.2", forecast[:mean_margin]
    assert_match(/5th–95th percentile: R\+6.5 to D\+12.8/, forecast[:range_5_95])
  end

  test "each poll arrives with everything needed to attribute a number to it" do
    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

    poll = payload[:polls].find { |entry| entry[:id] == polls(:maine_poll_one).id }
    assert_equal "Beacon Polling", poll[:pollster]
    assert_equal "July 10-14, 2026", poll[:fielded]
    assert_equal 812, poll[:sample_size]
    assert_equal "likely voters", poll[:population]
    assert_equal "example.com", poll[:source]
    assert_equal [ { candidate: "Jordan Ellis", party: "Democrat", pct: 47.5 },
                   { candidate: "Pat Rivers", party: "Republican", pct: 44.0 } ], poll[:results]
  end

  test "citable_poll_ids is exactly the polls in the payload — the set the validator holds citations to" do
    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

    assert_equal @polls.map(&:id).sort, payload[:citable_poll_ids].sort
    assert_equal payload[:polls].map { |poll| poll[:id] }.sort, payload[:citable_poll_ids].sort
  end

  test "the national picture travels with every piece, and the House number never travels alone" do
    # The fixture poll ends 2026-07-28 and ages out of the averaging window, so
    # read the average as of the fixture run's day rather than today.
    travel_to Time.utc(2026, 8, 1, 16)

    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)
    national = payload[:national]

    assert_equal "55%", national.dig(:senate, :dem_control)
    assert_equal 51.2, national.dig(:senate, :mean_dem_seats)
    assert_equal "48%", national.dig(:house, :dem_control)
    assert_match(/marginally firmer than it would otherwise be/, national.dig(:house, :error_model_note))
    assert_nil national.dig(:senate, :error_model_note)
    # No numerals at all now. This text used to quote the Phase 3 measurement
    # ("96% here against 84%"), which is one run's snapshot. Travelling with a
    # payload whose House number is 48%, that text would instruct the model to
    # publish figures contradicting the numbers beside it — and the citation
    # validator only checks poll ids, so nothing downstream could catch it.
    refute_match(/\d/, national.dig(:house, :error_model_note))
    # And it must not hand the writer another organisation's model as the
    # standard this one falls short of. The site borrows published values and
    # says so on the methodology page; that is not a claim of parity, and a
    # dispatch is the one place the stronger implication would go out under
    # our own byline. The model knows about 538 without being told, so the
    # prompt has to spend a sentence telling it not to reach for the
    # comparison — assert both that the name is gone and that the
    # instruction is present.
    refute_match(/538/, national.dig(:house, :error_model_note))
    assert_match(/Do not name another organisation's model/, national.dig(:house, :error_model_note))
    assert_equal "D+2.0", national.dig(:generic_ballot, :average)
    assert_equal 1, national.dig(:generic_ballot, :polls_in_average)
  end

  # Regression guard: this payload's generic_ballot average was built from a
  # bare Forecast::Averager with no house_effects lookup, so a daily brief
  # would attribute the unadjusted number to "our average" while every race
  # forecast in the same piece was built from the adjusted one.
  test "the generic-ballot average subtracts applied house effects, like every other average on the site" do
    # The fixture poll ends 2026-07-28 and ages out of the averaging window, so
    # read the average as of the fixture run's day rather than today.
    travel_to Time.utc(2026, 8, 1, 16)

    HouseEffect.create!(model_run: @run, pollster: pollsters(:delta_metrics),
                        effect_raw: 1.0, effect_shrunk: 1.0, residual_count: 5, applied: true)

    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

    # D+2.0 unadjusted (see the test above); the applied +1.0 effect comes off it.
    assert_equal "D+1.0", payload.dig(:national, :generic_ballot, :average)
  end

  # The first live brief written from this payload said Democrats were "short
  # of the 50 needed" in the Senate. 50 is the Republicans' number: the vice
  # president is a Republican, so a tie goes to them and Democrats need 51.
  # A model not given the thresholds reaches for its own.
  test "the seat thresholds the simulator counted against travel with the numbers" do
    payload = Newsroom::Context.daily_brief(model_run: @run)

    assert_equal 51, payload.dig(:national, :senate, :dem_seats_needed)
    assert_equal 50, payload.dig(:national, :senate, :rep_seats_needed)
    assert_match(/vice president is a Republican/, payload.dig(:national, :senate, :tiebreak))
    assert_equal 218, payload.dig(:national, :house, :seats_needed)
  end

  test "flipping the tiebreak in the params file flips whose number is which" do
    with_params(chambers: { vp_party: "dem" }) do
      senate = Newsroom::Context.daily_brief(model_run: @run).dig(:national, :senate)

      assert_equal 50, senate[:dem_seats_needed]
      assert_equal 51, senate[:rep_seats_needed]
      assert_match(/vice president is a Democrat/, senate[:tiebreak])
    end
  end

  test "with no generic-ballot polls the payload says so instead of inventing a number" do
    Poll.for_generic_ballot.destroy_all

    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

    assert_nil payload.dig(:national, :generic_ballot, :average)
    assert_match(/no generic-ballot polls/, payload.dig(:national, :generic_ballot, :note))
  end

  test "the countdown is computed from the election date in model_params.yml" do
    travel_to Time.zone.parse("2026-10-04 12:00:00") do
      payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

      assert_equal 30, payload[:days_to_election]
      assert_equal "November 3, 2026", payload[:election_date]
    end
  end

  test "the prior forecast is included so a reaction can say whether anything changed" do
    earlier = ModelRun.create!(status: :succeeded, trigger: :ingest, started_at: 3.days.before(@run.started_at))
    Forecast.create!(model_run: earlier, race: @race, p_dem_win: 0.54, p_rep_win: 0.46, mean_margin: 1.1)

    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

    assert_equal "54%", payload.dig(:race, :previous_forecast, :dem_win)
    assert_match(/ET\z/, payload.dig(:race, :previous_forecast, :from_run_at))
  end

  test "a movement note payload states the move in points, with its direction and span" do
    previous = ModelRun.create!(status: :succeeded, trigger: :cron,
                                started_at: 7.days.before(@run.started_at),
                                finished_at: 7.days.before(@run.started_at))
    Forecast.create!(model_run: previous, race: @race, p_dem_win: 0.50, p_rep_win: 0.50, mean_margin: 0.0)

    payload = Newsroom::Context.movement_note(race: @race, model_run: @run, previous_run: previous)

    assert_equal "movement_note", payload[:kind]
    assert_equal "+12.0 points of Democratic win probability", payload.dig(:movement, :change)
    assert_equal "the Democrat", payload.dig(:movement, :toward)
    assert_equal "50%", payload.dig(:movement, :from)
    assert_equal "62%", payload.dig(:movement, :to)
    assert_equal 7, payload.dig(:movement, :days_between)
  end

  test "a movement note may cite only the polls that arrived since the earlier run" do
    # The fixtures' polls were recorded before the comparison run, which is
    # what makes them the wrong thing to cite for movement since it.
    Poll.where(id: @polls.map(&:id)).update_all(created_at: 30.days.ago)
    previous = ModelRun.create!(status: :succeeded, trigger: :cron, started_at: 1.hour.ago, finished_at: 1.hour.ago)
    Forecast.create!(model_run: previous, race: @race, p_dem_win: 0.50, p_rep_win: 0.50, mean_margin: 0.0)
    fresh = create_poll(pollster: pollsters(:beacon_polling), race: @race, field_end: Date.current,
                        sample_size: 700, results: { dem: 49.0, rep: 44.0 })

    payload = Newsroom::Context.movement_note(race: @race, model_run: @run, previous_run: previous)

    assert_equal [ fresh.id ], payload[:citable_poll_ids]
  end

  test "the daily brief describes the board, not one race" do
    older = ModelRun.create!(status: :succeeded, trigger: :cron,
                             started_at: 7.days.before(@run.started_at),
                             finished_at: 7.days.before(@run.started_at))
    Forecast.create!(model_run: older, race: @race, p_dem_win: 0.40, p_rep_win: 0.60, mean_margin: -4.0)

    payload = Newsroom::Context.daily_brief(model_run: @run)

    assert_equal "daily_brief", payload[:kind]
    assert_nil payload[:race]
    assert_equal "48%", payload.dig(:national, :house, :dem_control)
    assert_equal [ { race: "Maine Senate", change: "+22.0 points of Democratic win probability",
                     from: "40%", to: "62%" } ], payload[:movers]
    assert_includes payload[:citable_poll_ids], polls(:generic_ballot_poll).id
    assert_equal "generic congressional ballot",
                 payload[:polls].find { |poll| poll[:id] == polls(:generic_ballot_poll).id }[:race]
  end

  test "the brief sees at most brief_poll_count recent polls" do
    with_params(newsroom: { brief_poll_count: 1 }) do
      payload = Newsroom::Context.daily_brief(model_run: @run)

      assert_equal 1, payload[:polls].size
      assert_equal 1, payload[:citable_poll_ids].size
    end
  end

  test "recent headlines are the ones this piece must not repeat" do
    Dispatch.create!(kind: :poll_reaction, race: races(:senate_florida_special), status: :published,
                     headline: "Florida moves", body_markdown: "Body.", published_at: Time.current)

    race_payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)
    brief_payload = Newsroom::Context.daily_brief(model_run: @run)

    assert_equal [ "New Maine poll shows tightening Senate race" ],
                 race_payload[:recent_headlines].map { |entry| entry[:headline] }
    assert_includes brief_payload[:recent_headlines].map { |entry| entry[:headline] }, "Florida moves"
  end

  # A headline a human pulled is the one the newsroom most needs to remember.
  # Scoping this list to published rows meant retraction erased the piece from
  # the newsroom's memory, leaving the writer free to re-assert exactly what an
  # editor had just taken down.
  test "a retracted dispatch stays in the don't-repeat list, flagged as retracted" do
    dispatches(:maine_poll_reaction).update!(status: :retracted)

    entry = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)[:recent_headlines].sole

    assert_equal "#{Newsroom::Context::RETRACTED_MARKER} New Maine poll shows tightening Senate race",
                 entry[:headline]
    assert entry[:retracted]
  end

  test "a published dispatch is not flagged" do
    entry = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)[:recent_headlines].sole

    assert_equal "New Maine poll shows tightening Senate race", entry[:headline]
    refute entry.key?(:retracted)
  end

  test "the brief remembers retracted national pieces too" do
    Dispatch.create!(kind: :daily_brief, status: :retracted, headline: "A brief the editor pulled",
                     body_markdown: "Body.", published_at: Time.current)

    headlines = Newsroom::Context.daily_brief(model_run: @run)[:recent_headlines].map { |entry| entry[:headline] }

    assert_includes headlines, "#{Newsroom::Context::RETRACTED_MARKER} A brief the editor pulled"
  end

  test "the payload is JSON the way the model will see it" do
    payload = Newsroom::Context.poll_reaction(race: @race, polls: @polls, model_run: @run)

    round_tripped = JSON.parse(JSON.generate(payload))
    assert_equal "Maine Senate", round_tripped.dig("race", "name")
  end
end
