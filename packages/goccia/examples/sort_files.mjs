// Example GocciaScript module: sort everyday files using a host-provided
// local takt decision engine under a strict call budget.
import { callsUsed, decide, limits, modelInfo } from "host:takt";

const CONFIDENCE_THRESHOLD = 0.5;

const FOLDERS = {
  folder: {
    type: "choice",
    instructions: "Choose the folder for this file",
    options: {
      receipts: "Invoices, bills, and payment receipts",
      photos: "Personal pictures, snapshots, and camera photos",
      travel: "Flight tickets, boarding passes, and hotel bookings",
      notes: "Handwritten notes, checklists, manuals, and drafts",
    },
  },
};

const FILES = [
  {
    name: "IMG_4899.jpg",
    preview: "Dental Clinic Invoice #882 — Balance due EUR 180.00",
  },
  {
    name: "LH901_boarding.pdf",
    preview: "Frankfurt to Lisbon — Seat 14A, Gate B22",
  },
  {
    name: "IMG_4821.jpg",
    preview: "Sunset over harbor cliffs — camera ISO 100 f/2.8",
  },
  {
    name: "concert_ticket.pdf",
    preview: "Town Hall String Quartet — Row C Seat 12, 19:30",
  },
];

const results = FILES.map((file) => {
  const response = decide(file.name + "\n" + file.preview, FOLDERS);
  const answer = response.answers.folder;
  const confident = answer.confidence > CONFIDENCE_THRESHOLD;
  return {
    name: file.name,
    preview: file.preview,
    action: confident ? "move" : "hold",
    destination: confident ? answer.choice : "review",
    topChoice: answer.choice,
    confidence: answer.confidence,
    probabilities: answer.probabilities,
    latencyMs: response.usage.latencyMs,
    inputTokens: response.usage.inputTokens,
  };
});

JSON.stringify({
  model: modelInfo(),
  threshold: CONFIDENCE_THRESHOLD,
  callsUsed: callsUsed(),
  maxCalls: limits().maxCalls,
  results,
});
