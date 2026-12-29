// Example GocciaScript module: sort sample files using host-provided
// local takt decisions and host-provided move/hold actions.
import { decide } from "host:takt";
import { move, hold } from "host:files";

const folders = {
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

const files = [
  "IMG_4899.jpg\nDental Clinic Invoice #882 — Balance due EUR 180.00",
  "LH901_boarding.pdf\nFrankfurt to Lisbon — Seat 14A, Gate B22",
  "IMG_4821.jpg\nSunset over harbor cliffs — camera ISO 100 f/2.8",
  "concert_ticket.pdf\nTown Hall String Quartet — Row C Seat 12, 19:30",
];

for (const file of files) {
  const { folder } =
    decide(file, folders).answers;

  if (folder.confidence > 0.5)
    move(file, folder.choice);
  else
    hold(file);
}
