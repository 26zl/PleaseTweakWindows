using FluentAssertions;
using PleaseTweakWindows.Services;
using Xunit;

namespace PleaseTweakWindows.Tests;

public class SessionUserCheckerTests
{
    [Theory]
    [InlineData(@"PC\admin", @"PC\alice", true)]
    [InlineData(@"PC\Alice", @"pc\alice", false)]
    [InlineData(@"PC\Alice", null, false)]
    [InlineData(null, @"PC\alice", false)]
    [InlineData(@"PC\Alice", "", false)]
    public void AreDifferentAccounts_OnlyWhenBothAreKnownAndDiffer(string? current, string? interactive, bool expected)
    {
        SessionUserChecker.AreDifferentAccounts(current, interactive).Should().Be(expected);
    }

    [Fact]
    public void GetMismatchMessage_NeverThrows()
    {
        var act = () => SessionUserChecker.GetMismatchMessage();

        act.Should().NotThrow();
    }
}
