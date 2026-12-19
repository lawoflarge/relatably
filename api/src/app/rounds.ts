export const home = "https://relatably.vercel.app/";

export const rounds = [
  {
    slug: "midnight-snack",
    question: "What’s the best midnight snack?",
    title: "Midnight snack game for friends",
    description: "Compare six midnight snacks in a quick group chat game. Make your pick, see the sample word cloud, then try the cold leftovers tiebreaker.",
    prompt: "Set a ten-second timer. Everyone chooses one thing they would eat straight from the fridge at midnight. Reveal your answers at the same time.",
    followUp: "Would your answer change if you had to eat it cold and share the last bite?",
    answers: { pizza: 32, cereal: 19, pickles: 4, noodles: 17, fries: 8, "ice cream": 20 },
  },
  {
    slug: "always-missing",
    question: "What always goes missing?",
    title: "The lost and found icebreaker",
    description: "Play a quick icebreaker about lost keys, odd socks and disappearing chargers. Choose a sticker, see the example results and compare stories.",
    prompt: "Picture the last time you were running late. What did you double back to find? Write it down before anyone answers aloud.",
    followUp: "Where was the strangest place you eventually found it?",
    answers: { keys: 31, socks: 23, pens: 8, charger: 14, lid: 5, remote: 19 },
  },
  {
    slug: "bad-day",
    question: "What fixes a bad day?",
    title: "A small comforts question for friends",
    description: "A quick check-in game for friends. Pick a small comfort, guess what your friend would choose and try a five-minute follow-up question.",
    prompt: "Each person picks one small comfort. Before sharing your own answer, guess your friend’s pick. Compare guesses when both of you are ready.",
    followUp: "Which of those would you choose if you only had five minutes?",
    answers: { naps: 28, music: 21, tea: 5, dogs: 15, walks: 12, friends: 19 },
  },
] as const;

export type Round = (typeof rounds)[number];

export function roundPath(round: Round) {
  return `/play/${round.slug}`;
}
