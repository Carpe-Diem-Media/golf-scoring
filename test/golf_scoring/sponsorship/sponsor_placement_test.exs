defmodule GolfScoring.Sponsorship.SponsorPlacementTest do
  use ExUnit.Case, async: false
  alias GolfScoring.Competition.Services.ConfigureRoundLayout
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures
  alias GolfScoring.SideCompetitions
  alias GolfScoring.Sponsorship
  alias GolfScoring.Sponsorship.SponsorPlacement
  alias GolfScoringWeb.StandingsFixtures

  setup do
    %{f: StandingsFixtures.sandbox_fixture!(:standard)}
  end

  test "an event admin can register a sponsor without media", %{f: f} do
    assert {:ok, %{state: :active, name: "Valley Golf"}} =
             Sponsorship.create_sponsor(f.admin, f.event.id, %{name: "Valley Golf"})
  end

  test "published placements reuse current content on only the selected surface", %{f: f} do
    c = challenge!(f)
    s = sponsor!(f)
    targets = [:event, {:round_hole, f.start_hole.id}, {:side_competition, c.id}]

    for target <- targets do
      assert {:ok, %{state: :draft} = p} = place(f, s, target)
      assert {:ok, []} = display(f, target)
      assert {:ok, %{state: :published}} = publish(f, p)
      assert {:error, :invalid_transition} = publish(f, p)
      assert {:ok, [%{name: "Valley Golf", image: nil, link: nil}]} = display(f, target)
    end

    assert {:ok, []} = display(f, {:round_hole, List.last(f.route).id})
    url = "https://example.org/info?a=1&b=2"
    media = "https://example.org/logo.png"

    assert {:ok, _} =
             edit(f, s, %{
               name: "Valley & Co",
               description: "Local golf",
               destination_url: url,
               media_url: media
             })

    for target <- targets do
      assert {:ok,
              [
                %{
                  name: "Valley & Co",
                  description: "Local golf",
                  link: %{href: ^url, rel: "noreferrer noopener", referrerpolicy: "no-referrer"},
                  image: %{
                    src: ^media,
                    alt: "Valley & Co",
                    referrerpolicy: "no-referrer",
                    loading: "lazy"
                  }
                }
              ]} = display(f, target)
    end
  end

  test "unsafe content fails on registration and update, and invalid stored URLs cannot render",
       %{f: f} do
    s = sponsor!(f)

    for key <- [:destination_url, :media_url],
        url <- [
          "javascript:alert(1)",
          "data:text/html,hi",
          "http://example.org",
          "//example.org",
          "https:///missing",
          "https://user@example.org",
          "https://bad host"
        ] do
      assert {:error, {:invalid_url, ^key}} = edit(f, s, %{key => url})

      assert {:error, {:invalid_url, ^key}} =
               Sponsorship.create_sponsor(f.admin, f.event.id, %{key => url, name: "Club"})
    end

    assert {:error, _} = edit(f, s, %{description: "<script>alert(1)</script>"})
    assert {:error, _} = edit(f, s, %{name: "<img onerror=alert(1)>"})
    assert {:error, _} = edit(f, s, %{"media_url" => "javascript:alert(1)"})
    {:ok, p} = place(f, s, :event)
    {:ok, _} = publish(f, p)
    {:ok, draft} = place(f, s, :event)

    Repo.query!(
      "UPDATE sponsors SET destination_url='javascript:alert(1)', media_url='data:text/html,bad' WHERE id=$1",
      [Ecto.UUID.dump!(s.id)]
    )

    assert {:error, {:invalid_url, _}} = publish(f, draft)
    assert {:ok, [%{image: nil, link: nil}]} = display(f, :event)
  end

  test "a missing image has no scoring dependency", %{f: f} do
    s = sponsor!(f)
    {:ok, _} = edit(f, s, %{media_url: "https://missing.invalid/logo.png"})
    target = {:round_hole, f.start_hole.id}
    {:ok, p} = place(f, s, target)
    {:ok, _} = publish(f, p)
    assert {:ok, [%{image: %{loading: "lazy"}}]} = display(f, target)
    assert {:ok, _} = edit(f, s, %{media_url: nil})
    assert {:ok, [%{image: nil}]} = display(f, target)
    StandingsFixtures.submit(f, f.group, f.entries, f.start_hole, 0)
  end

  test "archive preserves history and prevents stale publication, edits and new placements", %{
    f: f
  } do
    s = sponsor!(f)
    {:ok, live} = place(f, s, :event)
    {:ok, _} = publish(f, live)
    {:ok, draft} = place(f, s, :event)
    assert {:ok, %{state: :archived}} = Sponsorship.archive_sponsor(f.admin, f.event.id, s.id)
    assert {:error, :inactive_or_missing_sponsor} = publish(f, draft)
    assert {:error, :inactive_or_missing_sponsor} = place(f, s, :event)
    assert {:error, :inactive_or_missing_sponsor} = edit(f, s, %{name: "Edited"})
    assert {:ok, []} = display(f, :event)
    assert Repo.get!(SponsorPlacement, live.id).state == :published
    assert {:ok, %{state: :archived}} = archive(f, live)
    assert {:ok, %{state: :archived}} = archive(f, draft)
    assert {:error, :invalid_transition} = publish(f, live)
    assert {:error, :invalid_transition} = archive(f, live)
  end

  test "operations require a current event admin and direct Ash writes are denied", %{f: f} do
    s = sponsor!(f)
    {:ok, p} = place(f, s, :event)
    assert {:error, _} = Ash.update(p, %{}, action: :publish, actor: f.admin)

    for {role, status} <- [{"competition_manager", "active"}, {"event_admin", "revoked"}] do
      StandingsFixtures.role!(f, role, status)

      assert {:error, :forbidden} =
               Sponsorship.create_sponsor(f.admin, f.event.id, %{name: "Other"})

      assert {:error, :forbidden} = edit(f, s, %{name: "Other"})
      assert {:error, :forbidden} = place(f, s, :event)
      assert {:error, :forbidden} = publish(f, p)
      assert {:error, :forbidden} = archive(f, p)
      assert {:error, :forbidden} = display(f, :event)
    end
  end

  test "service and PostgreSQL both reject foreign sponsors, holes and challenges", %{f: f} do
    other = Fixtures.setup_submit_fixture!(2)
    s = sponsor!(f)
    foreign = sponsor!(other)
    c = challenge!(other)
    assert {:error, :inactive_or_missing_sponsor} = place(f, foreign, :event)
    assert {:error, :invalid_target} = place(f, s, {:round_hole, other.start_hole.id})
    assert {:error, :invalid_target} = place(f, s, {:side_competition, c.id})
    assert {:error, :invalid_target} = place(f, s, :leaderboard)
    {:ok, p} = place(other, foreign, :event)
    assert {:error, :placement_not_found} = publish(f, p)
    reject_sql(:foreign_key_violation, "'event',$1,$2,NULL,NULL,NULL", [f.event.id, foreign.id])

    reject_sql(:foreign_key_violation, "'round_hole',$1,$2,$3,$4,NULL", [
      f.event.id,
      s.id,
      f.round.id,
      other.start_hole.id
    ])

    reject_sql(:foreign_key_violation, "'round_hole',$1,$2,$3,$4,NULL", [
      f.event.id,
      s.id,
      other.round.id,
      other.start_hole.id
    ])

    reject_sql(:foreign_key_violation, "'side_competition',$1,$2,NULL,NULL,$3", [
      f.event.id,
      s.id,
      c.id
    ])

    reject_sql(:check_violation, "'round_hole',$1,$2,NULL,$3,NULL", [
      f.event.id,
      s.id,
      f.start_hole.id
    ])
  end

  test "replacing a pre-play hole removes its display slot without losing the sponsor", %{f: f} do
    {:ok, spare} =
      GolfScoring.GolfCatalog.configure_course_hole(
        f.event.id,
        %{course_id: f.course.id, hole_number: 19},
        actor: f.admin
      )

    {:ok, round} = GolfScoring.Competition.create_round(f.event.id, f.course.id, actor: f.admin)
    ids = Enum.map(f.catalog_holes, & &1.id)
    {:ok, [hole | _]} = ConfigureRoundLayout.run(f.admin, round.id, ids)
    s = sponsor!(f)
    {:ok, p} = place(f, s, {:round_hole, hole.id})
    {:ok, _} = publish(f, p)

    assert {:ok, [replacement | _]} =
             ConfigureRoundLayout.run(f.admin, round.id, [spare.id | tl(ids)])

    assert {:ok, []} = display(f, {:round_hole, replacement.id})
    assert {:ok, _} = place(f, s, {:round_hole, replacement.id})
  end

  defp reject_sql(code, values, ids) do
    sql =
      "INSERT INTO sponsor_placements (scope,event_id,sponsor_id,round_id,round_hole_id,side_competition_id) VALUES (#{values})"

    assert {:error, %Postgrex.Error{postgres: %{code: ^code}}} =
             Repo.query(sql, Enum.map(ids, &Ecto.UUID.dump!/1), mode: :savepoint)
  end

  defp sponsor!(f) do
    {:ok, sponsor} = Sponsorship.create_sponsor(f.admin, f.event.id, %{name: "Valley Golf"})
    sponsor
  end

  defp challenge!(f) do
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, c} =
      SideCompetitions.create_side_competition(f.admin, f.event.id, f.round.id, %{
        type: :longest_drive,
        round_hole_ids: [f.start_hole.id]
      })

    c
  end

  defp edit(f, s, attrs), do: Sponsorship.update_sponsor(f.admin, f.event.id, s.id, attrs)

  defp place(f, s, target),
    do: Sponsorship.create_sponsor_placement(f.admin, f.event.id, s.id, target)

  defp publish(f, p), do: Sponsorship.publish_sponsor_placement(f.admin, f.event.id, p.id)
  defp archive(f, p), do: Sponsorship.archive_sponsor_placement(f.admin, f.event.id, p.id)
  defp display(f, target), do: Sponsorship.published_content(f.admin, f.event.id, target)
end
