import type { Metadata } from 'next';
import { RaceCalendar } from '@/components/RaceCalendar';

export const metadata: Metadata = {
  title: 'Race Calendar',
  description:
    'Upcoming Sim Racing Alliance races and events across every sim we run.',
};

// The master calendar. /[sim]/calendar is this same component with a sim
// filter applied — see RaceCalendar.
export default function CalendarPage() {
  return <RaceCalendar />;
}
