import { Text } from "@/components/ui/text";
import { useNumCrossStore } from "@/store/numcross";
import { useThemeColors } from "@/utils/useThemeColors";
import { View, Pressable } from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";
import { router } from "expo-router";
import { Ionicons } from "@expo/vector-icons";
import type { Difficulty } from "@/numcross/engine/types";
import { formatTime } from "@/numcross/engine/scoring";

const DIFFICULTIES: Difficulty[] = ["Easy", "Medium", "Hard", "Expert"];

export default function NumCrossMenuScreen() {
  const colors = useThemeColors();
  const {
    selectedDifficulty,
    setDifficulty,
    totalScore,
    levelStreak,
    bestStreak,
    hintsPool,
    gamesPlayed,
    timerSec,
    startNewGame,
    continueGame,
    hasActiveGame,
    levelData,
  } = useNumCrossStore();

  const canContinue = hasActiveGame();

  return (
    <SafeAreaView style={{ flex: 1 }} className="font-sans">
      <View className="flex-1 px-5 pt-6 pb-10 justify-between">
        <View className="flex-row items-center justify-between">
          <Pressable
            onPress={() => router.replace("/")}
            className="p-3 bg-surface rounded-full border border-border"
            accessibilityLabel="All games"
          >
            <Ionicons name="grid-outline" size={22} color={colors.foreground} />
          </Pressable>
          <Pressable
            onPress={() => router.navigate("/settings")}
            className="p-3 bg-surface rounded-full border border-border"
            accessibilityLabel="Settings"
          >
            <Ionicons name="settings-outline" size={22} color={colors.foreground} />
          </Pressable>
        </View>

        <View className="items-center px-2">
          <Text className="text-5xl font-bold text-foreground">NumCross</Text>
          <Text className="text-lg text-muted mt-2 text-center">
            Place numbers so every equation adds up
          </Text>

          <View className="w-full mt-10 bg-surface border border-border rounded-2xl p-4 gap-3">
            <StatRow label="Games" value={String(gamesPlayed)} />
            <StatRow label="Score" value={String(totalScore)} />
            <StatRow label="Streak" value={`${levelStreak} (best ${bestStreak})`} />
            <StatRow label="Hints" value={String(hintsPool)} />
          </View>

          <View className="w-full mt-8">
            <View className="flex-row bg-surface rounded-full border border-border">
              {DIFFICULTIES.map((item) => {
                const active = selectedDifficulty === item;
                return (
                  <Pressable
                    key={item}
                    onPress={() => setDifficulty(item)}
                    className={`flex-1 items-center justify-center py-2 ${
                      active ? "bg-primary rounded-full" : "opacity-80"
                    }`}
                    accessibilityLabel={`${item} difficulty`}
                    accessibilityState={{ selected: active }}
                  >
                    <Text
                      className={`text-base font-semibold ${
                        active ? "text-background" : "text-muted"
                      }`}
                    >
                      {item}
                    </Text>
                  </Pressable>
                );
              })}
            </View>
          </View>
        </View>

        <View className="w-full gap-3">
          {canContinue ? (
            <Pressable
              onPress={continueGame}
              className="w-full items-center bg-primary/10 py-3 rounded-xl border border-border active:opacity-80"
              accessibilityLabel="Continue NumCross game"
            >
              <Text className="text-xl font-bold text-foreground">Continue</Text>
              <Text className="text-muted text-sm mt-0.5">
                {formatTime(timerSec)} · {levelData?.difficulty}
              </Text>
            </Pressable>
          ) : null}
          <Pressable
            onPress={() => startNewGame()}
            className="w-full items-center bg-primary py-4 rounded-xl active:opacity-80"
            accessibilityLabel="New NumCross game"
          >
            <Text className="text-background text-xl font-medium">New Game</Text>
          </Pressable>
        </View>
      </View>
    </SafeAreaView>
  );
}

function StatRow({ label, value }: { label: string; value: string }) {
  return (
    <View className="flex-row items-center justify-between">
      <Text className="text-base text-muted">{label}</Text>
      <Text className="text-base font-semibold text-foreground">{value}</Text>
    </View>
  );
}
